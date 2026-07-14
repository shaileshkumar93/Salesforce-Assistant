import { LightningElement, wire, track } from 'lwc';
import { refreshApex } from '@salesforce/apex';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import {
    IsConsoleNavigation,
    EnclosingTabId,
    setTabLabel,
    setTabIcon
} from 'lightning/platformWorkspaceApi';
import getCredentialInfo from '@salesforce/apex/AssistantController.getCredentialInfo';
import saveCredentials from '@salesforce/apex/AssistantController.saveCredentials';
import processRequest from '@salesforce/apex/AssistantController.processRequest';

const PROVIDER_META = {
    anthropic: { label: 'Claude', sublabel: 'Anthropic', glyph: '✶', model: 'claude-opus-4-8' },
    openai: { label: 'OpenAI', sublabel: 'GPT', glyph: '❋', model: 'gpt-4o-mini' },
    gemini: { label: 'Gemini', sublabel: 'Google', glyph: '✦', model: 'gemini-2.0-flash' }
};

const PROVIDER_ORDER = ['anthropic', 'openai', 'gemini'];

export default class SfAssistant extends LightningElement {
    @track provider = 'anthropic';
    @track apiKey = '';
    @track model = '';
    @track budget = '';

    // credits / budget
    @track tokenBudget = null;
    @track creditsLeft = null;
    @track tokensUsed = 0;

    view = 'config';
    isSaving = false;
    isSending = false;
    @track messages = [];
    userMessage = '';

    // session token usage
    @track sessionPrompt = 0;
    @track sessionCompletion = 0;
    @track sessionTotal = 0;
    lastModel = '';

    // workspace tab labelling (console navigation)
    @wire(IsConsoleNavigation) isConsoleNavigation;
    @wire(EnclosingTabId) enclosingTabId;

    _wiredCred;
    _messageSeq = 0;
    _lastRenderedCount = 0;
    _tabLabelled = false;

    @wire(getCredentialInfo)
    wiredCred(result) {
        this._wiredCred = result;
        if (result.data) {
            if (result.data.provider) {
                this.provider = result.data.provider;
            }
            this.model = result.data.model || '';
            this.lastModel = this.model || PROVIDER_META[this.provider].model;
            this.tokenBudget = result.data.tokenBudget;
            this.budget = result.data.tokenBudget != null ? String(result.data.tokenBudget) : '';
            this.tokensUsed = result.data.tokensUsed || 0;
            this.creditsLeft = result.data.creditsLeft;
            this.view = result.data.hasKey ? 'chat' : 'config';
        }
    }

    get hasBudget() {
        return this.tokenBudget !== null && this.tokenBudget !== undefined;
    }

    get creditsDisplay() {
        if (this.hasBudget) {
            const left = this.creditsLeft == null ? this.tokenBudget : this.creditsLeft;
            return Math.max(0, left).toLocaleString() + ' credits left';
        }
        return (this.tokensUsed || 0).toLocaleString() + ' tokens used';
    }

    get creditsLow() {
        return this.hasBudget && this.creditsLeft != null && this.creditsLeft <= this.tokenBudget * 0.1;
    }

    get creditsPillClass() {
        return this.creditsLow ? 'credit-pill credit-pill_low' : 'credit-pill';
    }

    // ---- view getters ----

    get isConfigView() {
        return this.view === 'config';
    }

    get isChatView() {
        return this.view === 'chat';
    }

    get providerCards() {
        return PROVIDER_ORDER.map((value) => {
            const meta = PROVIDER_META[value];
            const selected = value === this.provider;
            return {
                value,
                label: meta.label,
                sublabel: meta.sublabel,
                glyph: meta.glyph,
                selected,
                cardClass: selected ? 'provider-card provider-card_selected' : 'provider-card',
                ariaChecked: selected ? 'true' : 'false'
            };
        });
    }

    get modelPlaceholder() {
        return PROVIDER_META[this.provider] ? PROVIDER_META[this.provider].model : 'default model';
    }

    get providerLabel() {
        return PROVIDER_META[this.provider] ? PROVIDER_META[this.provider].label : this.provider;
    }

    get providerGlyph() {
        return PROVIDER_META[this.provider] ? PROVIDER_META[this.provider].glyph : '✶';
    }

    get activeModel() {
        return this.lastModel || (this.model || (PROVIDER_META[this.provider] && PROVIDER_META[this.provider].model));
    }

    get saveDisabled() {
        return this.isSaving || !this.apiKey;
    }

    get sendDisabled() {
        return this.isSending || !this.userMessage || !this.userMessage.trim();
    }

    get hasMessages() {
        return this.messages.length > 0;
    }

    get hasUsage() {
        return this.sessionTotal > 0;
    }

    // ---- config handlers ----

    selectProvider(event) {
        this.provider = event.currentTarget.dataset.value;
    }

    handleProviderKey(event) {
        if (event.key === 'Enter' || event.key === ' ') {
            event.preventDefault();
            this.provider = event.currentTarget.dataset.value;
        }
    }

    handleKeyChange(event) {
        this.apiKey = event.target.value;
    }

    handleModelChange(event) {
        this.model = event.target.value;
    }

    handleBudgetChange(event) {
        this.budget = event.target.value;
    }

    async saveKey() {
        if (!this.apiKey) {
            return;
        }
        this.isSaving = true;
        try {
            const budgetNum = this.budget ? parseInt(this.budget, 10) : null;
            await saveCredentials({
                provider: this.provider,
                apiKey: this.apiKey,
                model: this.model,
                tokenBudget: budgetNum
            });
            this.tokenBudget = budgetNum;
            this.creditsLeft = budgetNum == null ? null : budgetNum - (this.tokensUsed || 0);
            this.apiKey = '';
            this.lastModel = this.model || PROVIDER_META[this.provider].model;
            await refreshApex(this._wiredCred);
            this.view = 'chat';
            this.toast('Connected', 'Your API key was stored securely.', 'success');
        } catch (error) {
            this.toast('Could not save key', this.reduceError(error), 'error');
        } finally {
            this.isSaving = false;
        }
    }

    // ---- chat handlers ----

    editKey() {
        this.view = 'config';
    }

    handleMessageChange(event) {
        this.userMessage = event.target.value;
    }

    handleKeyDown(event) {
        if (event.key === 'Enter' && (event.metaKey || event.ctrlKey)) {
            this.send();
        }
    }

    async send() {
        const text = this.userMessage ? this.userMessage.trim() : '';
        if (!text || this.isSending) {
            return;
        }
        this.appendMessage('user', text, null);
        this.userMessage = '';
        const input = this.template.querySelector('.composer-input');
        if (input) {
            input.value = '';
        }
        this.isSending = true;
        try {
            const result = await processRequest({ userMessage: text });
            this.appendMessage('assistant', result.reply, result);
            this.trackUsage(result);
        } catch (error) {
            this.appendMessage('assistant', this.reduceError(error), null, true);
        } finally {
            this.isSending = false;
        }
    }

    clearChat() {
        this.messages = [];
        this.sessionPrompt = 0;
        this.sessionCompletion = 0;
        this.sessionTotal = 0;
    }

    fillSuggestion(event) {
        this.userMessage = event.currentTarget.dataset.text;
        const input = this.template.querySelector('.composer-input');
        if (input) {
            input.value = this.userMessage;
            input.focus();
        }
    }

    // ---- helpers ----

    trackUsage(result) {
        if (!result) {
            return;
        }
        this.sessionPrompt += result.promptTokens || 0;
        this.sessionCompletion += result.completionTokens || 0;
        this.sessionTotal += result.totalTokens || 0;
        this.tokensUsed = (this.tokensUsed || 0) + (result.totalTokens || 0);
        if (this.hasBudget) {
            this.creditsLeft = this.tokenBudget - this.tokensUsed;
        }
        if (result.model) {
            this.lastModel = result.model;
        }
    }

    appendMessage(role, text, result, isError) {
        this._messageSeq += 1;
        const isUser = role === 'user';
        let meta = null;
        if (!isUser && !isError && result) {
            meta =
                (result.model || '') +
                ' · ' +
                (result.totalTokens || 0) +
                ' tokens (' +
                (result.promptTokens || 0) +
                ' in / ' +
                (result.completionTokens || 0) +
                ' out)';
        }
        const accounts =
            !isUser && result && result.accounts && result.accounts.length ? result.accounts : null;
        const accountTable = !isUser && result ? this.buildTableView(result.accountTable) : null;
        this.messages = [
            ...this.messages,
            {
                id: this._messageSeq,
                text,
                meta,
                accounts,
                hasAccounts: !!accounts,
                accountTable,
                hasAccountTable: !!accountTable,
                isUser,
                avatar: isUser ? '🙂' : this.providerGlyph,
                rowClass: isUser ? 'msg msg_user' : 'msg msg_bot',
                bubbleClass: isError
                    ? 'bubble bubble_bot bubble_error'
                    : isUser
                    ? 'bubble bubble_user'
                    : 'bubble bubble_bot'
            }
        ];
    }

    // Converts the Apex AccountTable (columns + string-cell rows) into a
    // key-bearing shape the template can iterate safely.
    buildTableView(table) {
        if (!table || !table.rows || !table.rows.length) {
            return null;
        }
        const columns = table.columns.map((label, i) => ({ key: 'c' + i, label }));
        const rows = table.rows.map((row, ri) => ({
            key: row.recordId || 'r' + ri,
            cells: (row.cells || []).map((value, ci) => ({ key: 'r' + ri + 'c' + ci, value }))
        }));
        return { columns, rows, count: rows.length };
    }

    renderedCallback() {
        this.labelWorkspaceTab();
        if (this.messages.length !== this._lastRenderedCount || this.isSending) {
            this._lastRenderedCount = this.messages.length;
            const scroller = this.template.querySelector('.messages');
            if (scroller) {
                scroller.scrollTop = scroller.scrollHeight;
            }
        }
    }

    // Sets the workspace tab label/icon so it doesn't display "Loading…"
    // (applies when the app uses console navigation).
    labelWorkspaceTab() {
        if (this._tabLabelled || !this.isConsoleNavigation || !this.enclosingTabId) {
            return;
        }
        this._tabLabelled = true;
        setTabLabel(this.enclosingTabId, 'Salesforce Assistant').catch(() => {
            this._tabLabelled = false;
        });
        setTabIcon(this.enclosingTabId, 'utility:einstein').catch(() => {});
    }

    toast(title, message, variant) {
        this.dispatchEvent(new ShowToastEvent({ title, message, variant }));
    }

    reduceError(error) {
        if (error && Array.isArray(error.body)) {
            return error.body.map((e) => e.message).join(', ');
        }
        if (error && error.body && error.body.message) {
            return error.body.message;
        }
        if (error && error.message) {
            return error.message;
        }
        return 'An unexpected error occurred.';
    }
}

/**
 * Runs a single-turn "function calling" exchange against the configured AI
 * provider (OpenAI, Anthropic/Claude, or Gemini).
 *
 * Flow:
 *  1. Send the user's message plus the tool definitions to the model.
 *  2. If the model asks to call a tool, execute it via {@link AssistantFunctions}
 *     and send the result back to the model.
 *  3. Return the model's final natural-language answer plus the token usage
 *     accumulated across every callout in the exchange.
 *
 * The three providers use different request/response shapes for tool use, so
 * each has its own request builder and parser; the shared tool schema keeps the
 * two exposed tools (get_weather, get_account_info) consistent across them.
 */
public with sharing class LLMService {
    @TestVisible
    private static final String SYSTEM_PROMPT =
        'You are a helpful assistant embedded in Salesforce. ' +
        'You can call the provided tools to answer questions. ' +
        'Use get_weather for weather questions, get_account_info to look up a single Salesforce Account, ' +
        'and list_accounts to list multiple Accounts. ' +
        'If the user asks to see "all accounts" (or to list Accounts) without saying how many, ' +
        'ask them how many they want to see before calling list_accounts. ' +
        'If the user has not given the information a tool needs (such as an Account name/Id or a city), ' +
        'ask them for it instead of guessing. Keep answers concise and friendly.';

    private static final String WEATHER_DESC = 'Get the current weather conditions for a city or place.';
    private static final String ACCOUNT_DESC = 'Look up details for a Salesforce Account by its name or 15/18-character record Id.';
    private static final String LIST_DESC = 'List Salesforce Accounts, up to a requested number. Only call this once the user has specified how many Accounts they want to see.';
    private static final Integer CALLOUT_TIMEOUT_MS = 60000;

    /**
     * The model's final answer plus the token usage for the whole exchange
     * (summed across the tool round and the final-answer round).
     */
    public class LLMResult {
        @AuraEnabled
        public String reply;
        @AuraEnabled
        public String provider;
        @AuraEnabled
        public String model;
        @AuraEnabled
        public Integer promptTokens = 0;
        @AuraEnabled
        public Integer completionTokens = 0;
        @AuraEnabled
        public Integer totalTokens = 0;
        @AuraEnabled
        public List<AssistantFunctions.AccountCard> accounts = new List<AssistantFunctions.AccountCard>();
        @AuraEnabled
        public AssistantFunctions.AccountTable accountTable;

        private void recalcTotal() {
            totalTokens = promptTokens + completionTokens;
        }
    }

    /**
     * Executes the user request against the given provider and returns the
     * model's final answer plus token usage.
     *
     * @param provider One of: openai, anthropic, gemini.
     * @param apiKey The provider API key.
     * @param model Optional model override; a sensible default is used if blank.
     * @param userMessage The user's natural-language request.
     * @return An {@link LLMResult} with the reply text and token counts.
     */
    public static LLMResult run(String provider, String apiKey, String model, String userMessage) {
        if (String.isBlank(apiKey)) {
            throw new AssistantException('No API key is configured. Add your API key before sending a request.');
        }
        if (String.isBlank(userMessage)) {
            throw new AssistantException('Please enter a request.');
        }
        String normalized = String.isBlank(provider) ? 'openai' : provider.trim().toLowerCase();
        String resolvedModel = String.isBlank(model) ? defaultModel(normalized) : model.trim();

        AssistantFunctions.resetCollectedAccounts();
        LLMResult result;
        if (normalized == 'anthropic' || normalized == 'claude') {
            result = callAnthropic(apiKey, resolvedModel, userMessage);
        } else if (normalized == 'gemini' || normalized == 'google') {
            result = callGemini(apiKey, resolvedModel, userMessage);
        } else if (normalized == 'openai') {
            result = callOpenAI(apiKey, resolvedModel, userMessage);
        } else {
            throw new AssistantException('Unsupported provider "' + provider + '".');
        }
        result.provider = normalized;
        result.model = resolvedModel;
        result.accounts = AssistantFunctions.getCollectedAccounts();
        result.accountTable = AssistantFunctions.getCollectedTable();
        return result;
    }

    private static String defaultModel(String provider) {
        if (provider == 'anthropic' || provider == 'claude') {
            return 'claude-opus-4-8';
        }
        if (provider == 'gemini' || provider == 'google') {
            return 'gemini-2.0-flash';
        }
        return 'gpt-4o-mini';
    }

    // ---------------------------------------------------------------------
    // OpenAI (Chat Completions)
    // ---------------------------------------------------------------------

    private static LLMResult callOpenAI(String apiKey, String model, String userMessage) {
        LLMResult result = new LLMResult();
        Map<String, String> headers = new Map<String, String>{
            'Authorization' => 'Bearer ' + apiKey,
            'Content-Type' => 'application/json'
        };
        List<Object> messages = new List<Object>{
            new Map<String, Object>{ 'role' => 'system', 'content' => SYSTEM_PROMPT },
            new Map<String, Object>{ 'role' => 'user', 'content' => userMessage }
        };
        Map<String, Object> firstResponse = postJson(
            'https://api.openai.com/v1/chat/completions', headers,
            openAiBody(model, messages), 'OpenAI'
        );
        addOpenAiUsage(result, firstResponse);
        Map<String, Object> message = openAiMessage(firstResponse);
        List<Object> toolCalls = (List<Object>) message.get('tool_calls');
        if (toolCalls == null || toolCalls.isEmpty()) {
            result.reply = finalText(String.valueOf(message.get('content')));
            return result;
        }

        messages.add(message);
        for (Object toolCallObj : toolCalls) {
            Map<String, Object> toolCall = (Map<String, Object>) toolCallObj;
            Map<String, Object> fn = (Map<String, Object>) toolCall.get('function');
            String toolResult = AssistantFunctions.execute(
                String.valueOf(fn.get('name')),
                parseArguments(String.valueOf(fn.get('arguments')))
            );
            messages.add(new Map<String, Object>{
                'role' => 'tool',
                'tool_call_id' => toolCall.get('id'),
                'content' => toolResult
            });
        }
        Map<String, Object> secondResponse = postJson(
            'https://api.openai.com/v1/chat/completions', headers,
            openAiBody(model, messages), 'OpenAI'
        );
        addOpenAiUsage(result, secondResponse);
        result.reply = finalText(String.valueOf(openAiMessage(secondResponse).get('content')));
        return result;
    }

    private static void addOpenAiUsage(LLMResult result, Map<String, Object> response) {
        Map<String, Object> usage = (Map<String, Object>) response.get('usage');
        if (usage == null) {
            return;
        }
        result.promptTokens += intOf(usage.get('prompt_tokens'));
        result.completionTokens += intOf(usage.get('completion_tokens'));
        result.recalcTotal();
    }

    private static Map<String, Object> openAiBody(String model, List<Object> messages) {
        return new Map<String, Object>{
            'model' => model,
            'messages' => messages,
            'tools' => new List<Object>{
                openAiTool('get_weather', WEATHER_DESC, weatherSchema()),
                openAiTool('get_account_info', ACCOUNT_DESC, accountSchema()),
                openAiTool('list_accounts', LIST_DESC, listSchema())
            }
        };
    }

    private static Map<String, Object> openAiTool(String name, String description, Map<String, Object> schema) {
        return new Map<String, Object>{
            'type' => 'function',
            'function' => new Map<String, Object>{
                'name' => name,
                'description' => description,
                'parameters' => schema
            }
        };
    }

    private static Map<String, Object> openAiMessage(Map<String, Object> response) {
        List<Object> choices = (List<Object>) response.get('choices');
        if (choices == null || choices.isEmpty()) {
            throw new AssistantException('OpenAI returned no choices.');
        }
        return (Map<String, Object>) ((Map<String, Object>) choices[0]).get('message');
    }

    // ---------------------------------------------------------------------
    // Anthropic (Messages API)
    // ---------------------------------------------------------------------

    private static LLMResult callAnthropic(String apiKey, String model, String userMessage) {
        LLMResult result = new LLMResult();
        Map<String, String> headers = new Map<String, String>{
            'x-api-key' => apiKey,
            'anthropic-version' => '2023-06-01',
            'content-type' => 'application/json'
        };
        List<Object> messages = new List<Object>{
            new Map<String, Object>{ 'role' => 'user', 'content' => userMessage }
        };
        Map<String, Object> firstResponse = postJson(
            'https://api.anthropic.com/v1/messages', headers,
            anthropicBody(model, messages), 'Anthropic'
        );
        addAnthropicUsage(result, firstResponse);
        List<Object> content = (List<Object>) firstResponse.get('content');
        List<Object> toolUses = anthropicToolUses(content);
        if (toolUses.isEmpty()) {
            result.reply = finalText(anthropicText(content));
            return result;
        }

        messages.add(new Map<String, Object>{ 'role' => 'assistant', 'content' => content });
        List<Object> toolResults = new List<Object>();
        for (Object toolUseObj : toolUses) {
            Map<String, Object> toolUse = (Map<String, Object>) toolUseObj;
            String toolResult = AssistantFunctions.execute(
                String.valueOf(toolUse.get('name')),
                (Map<String, Object>) toolUse.get('input')
            );
            toolResults.add(new Map<String, Object>{
                'type' => 'tool_result',
                'tool_use_id' => toolUse.get('id'),
                'content' => toolResult
            });
        }
        messages.add(new Map<String, Object>{ 'role' => 'user', 'content' => toolResults });

        Map<String, Object> secondResponse = postJson(
            'https://api.anthropic.com/v1/messages', headers,
            anthropicBody(model, messages), 'Anthropic'
        );
        addAnthropicUsage(result, secondResponse);
        result.reply = finalText(anthropicText((List<Object>) secondResponse.get('content')));
        return result;
    }

    private static void addAnthropicUsage(LLMResult result, Map<String, Object> response) {
        Map<String, Object> usage = (Map<String, Object>) response.get('usage');
        if (usage == null) {
            return;
        }
        result.promptTokens += intOf(usage.get('input_tokens'));
        result.completionTokens += intOf(usage.get('output_tokens'));
        result.recalcTotal();
    }

    private static Map<String, Object> anthropicBody(String model, List<Object> messages) {
        return new Map<String, Object>{
            'model' => model,
            'max_tokens' => 1024,
            'system' => SYSTEM_PROMPT,
            'messages' => messages,
            'tools' => new List<Object>{
                anthropicTool('get_weather', WEATHER_DESC, weatherSchema()),
                anthropicTool('get_account_info', ACCOUNT_DESC, accountSchema()),
                anthropicTool('list_accounts', LIST_DESC, listSchema())
            }
        };
    }

    private static Map<String, Object> anthropicTool(String name, String description, Map<String, Object> schema) {
        return new Map<String, Object>{
            'name' => name,
            'description' => description,
            'input_schema' => schema
        };
    }

    private static List<Object> anthropicToolUses(List<Object> content) {
        List<Object> toolUses = new List<Object>();
        if (content == null) {
            return toolUses;
        }
        for (Object blockObj : content) {
            Map<String, Object> block = (Map<String, Object>) blockObj;
            if ('tool_use'.equals(block.get('type'))) {
                toolUses.add(block);
            }
        }
        return toolUses;
    }

    private static String anthropicText(List<Object> content) {
        if (content == null) {
            return null;
        }
        List<String> parts = new List<String>();
        for (Object blockObj : content) {
            Map<String, Object> block = (Map<String, Object>) blockObj;
            if ('text'.equals(block.get('type')) && block.get('text') != null) {
                parts.add(String.valueOf(block.get('text')));
            }
        }
        return parts.isEmpty() ? null : String.join(parts, '\n');
    }

    // ---------------------------------------------------------------------
    // Gemini (generateContent)
    // ---------------------------------------------------------------------

    private static LLMResult callGemini(String apiKey, String model, String userMessage) {
        LLMResult result = new LLMResult();
        Map<String, String> headers = new Map<String, String>{ 'Content-Type' => 'application/json' };
        String endpoint = 'https://generativelanguage.googleapis.com/v1beta/models/' +
            model + ':generateContent?key=' + EncodingUtil.urlEncode(apiKey, 'UTF-8');
        List<Object> contents = new List<Object>{
            new Map<String, Object>{
                'role' => 'user',
                'parts' => new List<Object>{ new Map<String, Object>{ 'text' => userMessage } }
            }
        };
        Map<String, Object> firstResponse = postJson(endpoint, headers, geminiBody(contents), 'Gemini');
        addGeminiUsage(result, firstResponse);
        Map<String, Object> candidate = geminiContent(firstResponse);
        List<Object> parts = candidate == null ? null : (List<Object>) candidate.get('parts');
        List<Object> functionCalls = geminiFunctionCalls(parts);
        if (functionCalls.isEmpty()) {
            result.reply = finalText(geminiText(parts));
            return result;
        }

        contents.add(candidate);
        List<Object> responseParts = new List<Object>();
        for (Object fcObj : functionCalls) {
            Map<String, Object> functionCall = (Map<String, Object>) fcObj;
            String name = String.valueOf(functionCall.get('name'));
            Map<String, Object> args = (Map<String, Object>) functionCall.get('args');
            String toolResult = AssistantFunctions.execute(name, args);
            responseParts.add(new Map<String, Object>{
                'functionResponse' => new Map<String, Object>{
                    'name' => name,
                    'response' => new Map<String, Object>{ 'result' => toolResult }
                }
            });
        }
        contents.add(new Map<String, Object>{ 'role' => 'user', 'parts' => responseParts });

        Map<String, Object> secondResponse = postJson(endpoint, headers, geminiBody(contents), 'Gemini');
        addGeminiUsage(result, secondResponse);
        Map<String, Object> finalCandidate = geminiContent(secondResponse);
        result.reply = finalText(geminiText(finalCandidate == null ? null : (List<Object>) finalCandidate.get('parts')));
        return result;
    }

    private static void addGeminiUsage(LLMResult result, Map<String, Object> response) {
        Map<String, Object> usage = (Map<String, Object>) response.get('usageMetadata');
        if (usage == null) {
            return;
        }
        result.promptTokens += intOf(usage.get('promptTokenCount'));
        result.completionTokens += intOf(usage.get('candidatesTokenCount'));
        result.recalcTotal();
    }

    private static Map<String, Object> geminiBody(List<Object> contents) {
        return new Map<String, Object>{
            'system_instruction' => new Map<String, Object>{
                'parts' => new List<Object>{ new Map<String, Object>{ 'text' => SYSTEM_PROMPT } }
            },
            'contents' => contents,
            'tools' => new List<Object>{
                new Map<String, Object>{
                    'function_declarations' => new List<Object>{
                        geminiTool('get_weather', WEATHER_DESC, weatherSchema()),
                        geminiTool('get_account_info', ACCOUNT_DESC, accountSchema()),
                        geminiTool('list_accounts', LIST_DESC, listSchema())
                    }
                }
            }
        };
    }

    private static Map<String, Object> geminiTool(String name, String description, Map<String, Object> schema) {
        return new Map<String, Object>{
            'name' => name,
            'description' => description,
            'parameters' => schema
        };
    }

    private static Map<String, Object> geminiContent(Map<String, Object> response) {
        List<Object> candidates = (List<Object>) response.get('candidates');
        if (candidates == null || candidates.isEmpty()) {
            return null;
        }
        return (Map<String, Object>) ((Map<String, Object>) candidates[0]).get('content');
    }

    private static List<Object> geminiFunctionCalls(List<Object> parts) {
        List<Object> calls = new List<Object>();
        if (parts == null) {
            return calls;
        }
        for (Object partObj : parts) {
            Map<String, Object> part = (Map<String, Object>) partObj;
            if (part.get('functionCall') != null) {
                calls.add(part.get('functionCall'));
            }
        }
        return calls;
    }

    private static String geminiText(List<Object> parts) {
        if (parts == null) {
            return null;
        }
        List<String> text = new List<String>();
        for (Object partObj : parts) {
            Map<String, Object> part = (Map<String, Object>) partObj;
            if (part.get('text') != null) {
                text.add(String.valueOf(part.get('text')));
            }
        }
        return text.isEmpty() ? null : String.join(text, '\n');
    }

    // ---------------------------------------------------------------------
    // Shared helpers
    // ---------------------------------------------------------------------

    private static Map<String, Object> weatherSchema() {
        return new Map<String, Object>{
            'type' => 'object',
            'properties' => new Map<String, Object>{
                'location' => new Map<String, Object>{
                    'type' => 'string',
                    'description' => 'City or place name, e.g. "London" or "San Francisco".'
                }
            },
            'required' => new List<String>{ 'location' }
        };
    }

    private static Map<String, Object> accountSchema() {
        return new Map<String, Object>{
            'type' => 'object',
            'properties' => new Map<String, Object>{
                'nameOrId' => new Map<String, Object>{
                    'type' => 'string',
                    'description' => 'Account name (full or partial) or a 15/18-character Account Id.'
                }
            },
            'required' => new List<String>{ 'nameOrId' }
        };
    }

    private static Map<String, Object> listSchema() {
        return new Map<String, Object>{
            'type' => 'object',
            'properties' => new Map<String, Object>{
                'limit' => new Map<String, Object>{
                    'type' => 'integer',
                    'description' => 'How many Accounts to return (1-200).'
                }
            },
            'required' => new List<String>{ 'limit' }
        };
    }

    private static Map<String, Object> parseArguments(String argumentsJson) {
        if (String.isBlank(argumentsJson)) {
            return new Map<String, Object>();
        }
        try {
            return (Map<String, Object>) JSON.deserializeUntyped(argumentsJson);
        } catch (Exception e) {
            return new Map<String, Object>();
        }
    }

    private static Integer intOf(Object value) {
        return value == null ? 0 : Integer.valueOf(Decimal.valueOf(String.valueOf(value)).round());
    }

    private static String finalText(String text) {
        return String.isBlank(text)
            ? 'I processed your request but did not receive any text to show.'
            : text;
    }

    private static Map<String, Object> postJson(
        String endpoint, Map<String, String> headers, Map<String, Object> body, String label
    ) {
        HttpRequest request = new HttpRequest();
        request.setEndpoint(endpoint);
        request.setMethod('POST');
        request.setTimeout(CALLOUT_TIMEOUT_MS);
        for (String key : headers.keySet()) {
            request.setHeader(key, headers.get(key));
        }
        request.setBody(JSON.serialize(body, true));
        HttpResponse response = new Http().send(request);
        Integer status = response.getStatusCode();
        if (status < 200 || status >= 300) {
            throw new AssistantException(
                'The ' + label + ' API returned HTTP ' + status + '. ' + snippet(response.getBody())
            );
        }
        return (Map<String, Object>) JSON.deserializeUntyped(response.getBody());
    }

    private static String snippet(String body) {
        if (String.isBlank(body)) {
            return '';
        }
        return body.length() > 300 ? body.substring(0, 300) : body;
    }
}

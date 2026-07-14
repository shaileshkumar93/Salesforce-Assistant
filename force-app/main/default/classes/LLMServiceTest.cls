@isTest
private class LLMServiceTest {
    @TestSetup
    static void setup() {
        insert new Account(Name = 'Acme', Type = 'Prospect', Industry = 'Technology');
    }

    @isTest
    static void openAiToolCallFlow() {
        Test.setMock(HttpCalloutMock.class, new LLMServiceMock('openai', 'TOOL'));
        Test.startTest();
        LLMService.LLMResult result = LLMService.run('openai', 'sk-test', 'gpt-4o-mini', 'Tell me about Acme');
        Test.stopTest();
        System.assertEquals('Acme is a great account.', result.reply);
        System.assertEquals('openai', result.provider);
        System.assertEquals('gpt-4o-mini', result.model);
        // Two callouts (tool round + final), 100 prompt + 20 completion each.
        System.assertEquals(200, result.promptTokens);
        System.assertEquals(40, result.completionTokens);
        System.assertEquals(240, result.totalTokens);
        // The tool call resolved a real Account, captured for tabular display.
        System.assertEquals(1, result.accounts.size());
        System.assertEquals('Acme', result.accounts[0].name);
        System.assert(!result.accounts[0].fields.isEmpty(), 'Expected populated account fields.');
    }

    @isTest
    static void openAiListAccountsFlow() {
        insert new List<Account>{
            new Account(Name = 'Zeta Co', Type = 'Prospect'),
            new Account(Name = 'Beta Co', Type = 'Customer')
        };
        Test.setMock(HttpCalloutMock.class, new LLMServiceMock('openai', 'LIST'));
        Test.startTest();
        LLMService.LLMResult result = LLMService.run('openai', 'sk-test', null, 'Show me 2 accounts');
        Test.stopTest();
        System.assertEquals('Here are the accounts.', result.reply);
        System.assertNotEquals(null, result.accountTable, 'A list table should be returned.');
        System.assertEquals(2, result.accountTable.rows.size(), 'Limit of 2 should yield two rows.');
        System.assert(result.accounts == null || result.accounts.isEmpty(), 'List mode should not produce single-account cards.');
    }

    @isTest
    static void openAiNoToolFlow() {
        Test.setMock(HttpCalloutMock.class, new LLMServiceMock('openai', 'NOTOOL'));
        Test.startTest();
        LLMService.LLMResult result = LLMService.run('openai', 'sk-test', null, 'Hi');
        Test.stopTest();
        System.assertEquals('Hello there!', result.reply);
        System.assertEquals('gpt-4o-mini', result.model, 'Blank model should resolve to the default.');
        System.assertEquals(120, result.totalTokens);
    }

    @isTest
    static void anthropicToolCallFlow() {
        Test.setMock(HttpCalloutMock.class, new LLMServiceMock('anthropic', 'TOOL'));
        Test.startTest();
        LLMService.LLMResult result = LLMService.run('anthropic', 'sk-ant', null, 'Tell me about Acme');
        Test.stopTest();
        System.assertEquals('Acme is a great account.', result.reply);
        System.assertEquals('claude-opus-4-8', result.model);
        System.assertEquals(240, result.totalTokens);
    }

    @isTest
    static void anthropicNoToolFlow() {
        Test.setMock(HttpCalloutMock.class, new LLMServiceMock('anthropic', 'NOTOOL'));
        Test.startTest();
        LLMService.LLMResult result = LLMService.run('claude', 'sk-ant', 'claude-opus-4-8', 'Hi');
        Test.stopTest();
        System.assertEquals('Hello there!', result.reply);
        System.assertEquals(120, result.totalTokens);
    }

    @isTest
    static void geminiToolCallFlow() {
        Test.setMock(HttpCalloutMock.class, new LLMServiceMock('gemini', 'TOOL'));
        Test.startTest();
        LLMService.LLMResult result = LLMService.run('gemini', 'g-key', null, 'Tell me about Acme');
        Test.stopTest();
        System.assertEquals('Acme is a great account.', result.reply);
        System.assertEquals('gemini-2.0-flash', result.model);
        System.assertEquals(240, result.totalTokens);
    }

    @isTest
    static void geminiNoToolFlow() {
        Test.setMock(HttpCalloutMock.class, new LLMServiceMock('gemini', 'NOTOOL'));
        Test.startTest();
        LLMService.LLMResult result = LLMService.run('google', 'g-key', 'gemini-2.0-flash', 'Hi');
        Test.stopTest();
        System.assertEquals('Hello there!', result.reply);
        System.assertEquals(120, result.totalTokens);
    }

    @isTest
    static void providerErrorSurfacesException() {
        Test.setMock(HttpCalloutMock.class, new LLMServiceMock('openai', 'ERROR'));
        Test.startTest();
        try {
            LLMService.run('openai', 'sk-test', null, 'Hi');
            System.assert(false, 'Expected an AssistantException.');
        } catch (AssistantException e) {
            System.assert(e.getMessage().contains('HTTP 400'), 'Expected the HTTP status in the message.');
        }
        Test.stopTest();
    }

    @isTest
    static void blankApiKeyThrows() {
        try {
            LLMService.run('openai', '', null, 'Hi');
            System.assert(false, 'Expected an AssistantException.');
        } catch (AssistantException e) {
            System.assert(e.getMessage().containsIgnoreCase('api key'), 'Expected an API key message.');
        }
    }

    @isTest
    static void blankMessageThrows() {
        try {
            LLMService.run('openai', 'sk-test', null, '   ');
            System.assert(false, 'Expected an AssistantException.');
        } catch (AssistantException e) {
            System.assert(e.getMessage().containsIgnoreCase('request'), 'Expected a request message.');
        }
    }

    @isTest
    static void unsupportedProviderThrows() {
        try {
            LLMService.run('llama', 'key', null, 'Hi');
            System.assert(false, 'Expected an AssistantException.');
        } catch (AssistantException e) {
            System.assert(e.getMessage().containsIgnoreCase('unsupported'), 'Expected an unsupported message.');
        }
    }
}

@isTest
private class LLMServiceTest {
  @TestSetup
  static void setup() {
    insert new Account(
      Name = 'Acme',
      Type = 'Prospect',
      Industry = 'Technology'
    );
  }

  @isTest
  static void openAiToolCallFlow() {
    Test.setMock(HttpCalloutMock.class, new LLMServiceMock('openai', 'TOOL'));
    Test.startTest();
    LLMService.LLMResult result = LLMService.run(
      'openai',
      'sk-test',
      'gpt-4o-mini',
      'Tell me about Acme'
    );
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
    System.assert(
      !result.accounts[0].fields.isEmpty(),
      'Expected populated account fields.'
    );
  }

  @isTest
  static void openAiListAccountsFlow() {
    insert new List<Account>{
      new Account(Name = 'Zeta Co', Type = 'Prospect'),
      new Account(Name = 'Beta Co', Type = 'Customer')
    };
    Test.setMock(HttpCalloutMock.class, new LLMServiceMock('openai', 'LIST'));
    Test.startTest();
    LLMService.LLMResult result = LLMService.run(
      'openai',
      'sk-test',
      null,
      'Show me 2 accounts'
    );
    Test.stopTest();
    System.assertEquals('Here are the accounts.', result.reply);
    System.assertNotEquals(
      null,
      result.accountTable,
      'A list table should be returned.'
    );
    System.assertEquals(
      2,
      result.accountTable.rows.size(),
      'Limit of 2 should yield two rows.'
    );
    System.assert(
      result.accounts == null || result.accounts.isEmpty(),
      'List mode should not produce single-account cards.'
    );
  }

  @isTest
  static void openAiNoToolFlow() {
    Test.setMock(HttpCalloutMock.class, new LLMServiceMock('openai', 'NOTOOL'));
    Test.startTest();
    LLMService.LLMResult result = LLMService.run(
      'openai',
      'sk-test',
      null,
      'Hi'
    );
    Test.stopTest();
    System.assertEquals('Hello there!', result.reply);
    System.assertEquals(
      'gpt-4o-mini',
      result.model,
      'Blank model should resolve to the default.'
    );
    System.assertEquals(120, result.totalTokens);
  }

  @isTest
  static void anthropicToolCallFlow() {
    Test.setMock(
      HttpCalloutMock.class,
      new LLMServiceMock('anthropic', 'TOOL')
    );
    Test.startTest();
    LLMService.LLMResult result = LLMService.run(
      'anthropic',
      'sk-ant',
      null,
      'Tell me about Acme'
    );
    Test.stopTest();
    System.assertEquals('Acme is a great account.', result.reply);
    System.assertEquals('claude-opus-4-8', result.model);
    System.assertEquals(240, result.totalTokens);
  }

  @isTest
  static void anthropicNoToolFlow() {
    Test.setMock(
      HttpCalloutMock.class,
      new LLMServiceMock('anthropic', 'NOTOOL')
    );
    Test.startTest();
    LLMService.LLMResult result = LLMService.run(
      'claude',
      'sk-ant',
      'claude-opus-4-8',
      'Hi'
    );
    Test.stopTest();
    System.assertEquals('Hello there!', result.reply);
    System.assertEquals(120, result.totalTokens);
  }

  @isTest
  static void geminiToolCallFlow() {
    Test.setMock(HttpCalloutMock.class, new LLMServiceMock('gemini', 'TOOL'));
    Test.startTest();
    LLMService.LLMResult result = LLMService.run(
      'gemini',
      'g-key',
      null,
      'Tell me about Acme'
    );
    Test.stopTest();
    System.assertEquals('Acme is a great account.', result.reply);
    System.assertEquals('gemini-2.0-flash', result.model);
    System.assertEquals(240, result.totalTokens);
  }

  @isTest
  static void geminiNoToolFlow() {
    Test.setMock(HttpCalloutMock.class, new LLMServiceMock('gemini', 'NOTOOL'));
    Test.startTest();
    LLMService.LLMResult result = LLMService.run(
      'google',
      'g-key',
      'gemini-2.0-flash',
      'Hi'
    );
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
      System.assert(
        e.getMessage().contains('HTTP 400'),
        'Expected the HTTP status in the message.'
      );
    }
    Test.stopTest();
  }

  @isTest
  static void historyIsSentForContext() {
    List<LLMService.ChatTurn> history = new List<LLMService.ChatTurn>{
      turn('user', 'My name is Sam'),
      turn('assistant', 'Nice to meet you, Sam.')
    };
    Test.setMock(HttpCalloutMock.class, new LLMServiceMock('openai', 'NOTOOL'));
    Test.startTest();
    LLMService.LLMResult result = LLMService.run(
      'openai',
      'sk-test',
      null,
      'What is my name?',
      history
    );
    Test.stopTest();
    System.assertEquals('Hello there!', result.reply);
    System.assert(
      LLMServiceMock.lastBody.contains('My name is Sam'),
      'Prior turns should be included in the provider request.'
    );
  }

  @isTest
  static void historyIsTrimmedToWindow() {
    List<LLMService.ChatTurn> history = new List<LLMService.ChatTurn>();
    for (Integer i = 0; i < 30; i++) {
      history.add(turn(Math.mod(i, 2) == 0 ? 'user' : 'assistant', 'msg' + i));
    }
    Test.setMock(HttpCalloutMock.class, new LLMServiceMock('openai', 'NOTOOL'));
    Test.startTest();
    LLMService.run('openai', 'sk-test', null, 'now', history);
    Test.stopTest();
    System.assert(
      LLMServiceMock.lastBody.contains('"msg29"'),
      'Recent turns should remain.'
    );
    System.assert(
      !LLMServiceMock.lastBody.contains('"msg0"'),
      'Oldest turns should be trimmed out.'
    );
  }

  private static LLMService.ChatTurn turn(String role, String content) {
    LLMService.ChatTurn t = new LLMService.ChatTurn();
    t.role = role;
    t.content = content;
    return t;
  }

  @isTest
  static void debugCapturesRequestAndResponse() {
    Test.setMock(HttpCalloutMock.class, new LLMServiceMock('openai', 'NOTOOL'));
    Test.startTest();
    LLMService.LLMResult result = LLMService.run(
      'openai',
      'sk-test',
      null,
      'Hi',
      null
    );
    Test.stopTest();
    System.assertEquals(
      1,
      result.debug.size(),
      'One callout should be captured.'
    );
    System.assertEquals(200, result.debug[0].statusCode);
    System.assert(
      result.debug[0].requestBody.contains('gpt-4o-mini'),
      'Request body should be captured.'
    );
    System.assert(
      result.debug[0].responseBody.contains('Hello there!'),
      'Response body should be captured.'
    );
  }

  @isTest
  static void blankApiKeyThrows() {
    try {
      LLMService.run('openai', '', null, 'Hi');
      System.assert(false, 'Expected an AssistantException.');
    } catch (AssistantException e) {
      System.assert(
        e.getMessage().containsIgnoreCase('api key'),
        'Expected an API key message.'
      );
    }
  }

  @isTest
  static void blankMessageThrows() {
    try {
      LLMService.run('openai', 'sk-test', null, '   ');
      System.assert(false, 'Expected an AssistantException.');
    } catch (AssistantException e) {
      System.assert(
        e.getMessage().containsIgnoreCase('request'),
        'Expected a request message.'
      );
    }
  }

  @isTest
  static void unsupportedProviderThrows() {
    try {
      LLMService.run('llama', 'key', null, 'Hi');
      System.assert(false, 'Expected an AssistantException.');
    } catch (AssistantException e) {
      System.assert(
        e.getMessage().containsIgnoreCase('unsupported'),
        'Expected an unsupported message.'
      );
    }
  }
}

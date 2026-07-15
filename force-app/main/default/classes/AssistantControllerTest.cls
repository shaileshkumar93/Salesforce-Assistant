@isTest
private class AssistantControllerTest {
  @isTest
  static void credentialInfoEmptyWhenUnset() {
    AssistantController.CredentialInfo info = AssistantController.getCredentialInfo();
    System.assertEquals(
      false,
      info.hasKey,
      'No key should be configured initially.'
    );
    System.assertEquals(0, info.tokensUsed, 'No tokens used initially.');
  }

  @isTest
  static void saveAndReadCredentials() {
    Test.startTest();
    AssistantController.saveCredentials(
      'OpenAI',
      'sk-test-123',
      'gpt-4o-mini',
      500000
    );
    Test.stopTest();
    AssistantController.CredentialInfo info = AssistantController.getCredentialInfo();
    System.assertEquals(true, info.hasKey, 'Key should now be present.');
    System.assertEquals(
      'openai',
      info.provider,
      'Provider should be normalized to lowercase.'
    );
    System.assertEquals('gpt-4o-mini', info.model, 'Model should be stored.');
    System.assertEquals(500000, info.tokenBudget, 'Budget should be stored.');
    System.assertEquals(
      500000,
      info.creditsLeft,
      'Credits left equals budget with no usage.'
    );
  }

  @isTest
  static void switchModelWithoutReenteringKey() {
    // First save establishes the key.
    AssistantController.saveCredentials(
      'openai',
      'sk-original',
      'gpt-4o-mini',
      null
    );
    // Second save changes provider + model with a blank key — key must be kept.
    AssistantController.saveCredentials(
      'anthropic',
      '',
      'claude-opus-4-8',
      null
    );
    AssistantController.CredentialInfo info = AssistantController.getCredentialInfo();
    System.assertEquals(
      true,
      info.hasKey,
      'The stored key should be retained.'
    );
    System.assertEquals('anthropic', info.provider, 'Provider should update.');
    System.assertEquals('claude-opus-4-8', info.model, 'Model should update.');
  }

  @isTest
  static void saveCredentialsRequiresKey() {
    try {
      AssistantController.saveCredentials('openai', '', null, null);
      System.assert(false, 'Expected an exception for a blank key.');
    } catch (AuraHandledException e) {
      System.assert(true);
    }
  }

  @isTest
  static void saveCredentialsRequiresProvider() {
    try {
      AssistantController.saveCredentials('', 'sk-test', null, null);
      System.assert(false, 'Expected an exception for a blank provider.');
    } catch (AuraHandledException e) {
      System.assert(true);
    }
  }

  @isTest
  static void processRequestWithoutCredentials() {
    try {
      AssistantController.processRequest('Hello', null);
      System.assert(false, 'Expected an exception when no key is configured.');
    } catch (AuraHandledException e) {
      System.assert(true);
    }
  }

  @isTest
  static void processRequestReturnsAnswerAndTracksCredits() {
    insert new Account(Name = 'Acme', Type = 'Prospect');
    AssistantController.saveCredentials(
      'openai',
      'sk-test',
      'gpt-4o-mini',
      1000
    );
    Test.setMock(HttpCalloutMock.class, new LLMServiceMock('openai', 'TOOL'));
    Test.startTest();
    LLMService.LLMResult result = AssistantController.processRequest(
      'Tell me about Acme',
      null
    );
    Test.stopTest();
    System.assertEquals('Acme is a great account.', result.reply);
    System.assertEquals('gpt-4o-mini', result.model);
    System.assertEquals(240, result.totalTokens);

    List<Assistant_Usage_Log__c> logs = [
      SELECT Provider__c, Model__c, Total_Tokens__c
      FROM Assistant_Usage_Log__c
    ];
    System.assertEquals(1, logs.size(), 'A usage log should be recorded.');
    System.assertEquals('openai', logs[0].Provider__c);
    System.assertEquals(240, logs[0].Total_Tokens__c);

    AssistantController.CredentialInfo info = AssistantController.getCredentialInfo();
    System.assertEquals(
      240,
      info.tokensUsed,
      'Tokens used should reflect the logged request.'
    );
    System.assertEquals(
      760,
      info.creditsLeft,
      'Credits left = budget (1000) minus used (240).'
    );
  }

  @isTest
  static void processRequestSurfacesProviderError() {
    AssistantController.saveCredentials('openai', 'sk-test', null, null);
    Test.setMock(HttpCalloutMock.class, new LLMServiceMock('openai', 'ERROR'));
    Test.startTest();
    try {
      AssistantController.processRequest('Hi', null);
      System.assert(false, 'Expected an exception from the provider error.');
    } catch (AuraHandledException e) {
      System.assert(true);
    }
    Test.stopTest();
  }
}

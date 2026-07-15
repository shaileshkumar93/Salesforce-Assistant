/**
 * Lightning controller for the Salesforce Assistant LWC. Handles storing the
 * provider API key in the protected {@code openAICreds__c} custom setting and
 * running user requests through {@link LLMService} (which performs the
 * function-calling round trip).
 */
public with sharing class AssistantController {
  private static final String SETTING_NAME = 'Default';

  /**
   * Lightweight, key-free view of the stored credentials for the UI. Never
   * returns the API key itself.
   */
  public class CredentialInfo {
    @AuraEnabled
    public Boolean hasKey;
    @AuraEnabled
    public String provider;
    @AuraEnabled
    public String model;
    @AuraEnabled
    public Decimal tokenBudget;
    @AuraEnabled
    public Decimal tokensUsed;
    @AuraEnabled
    public Decimal creditsLeft;
  }

  /**
   * Returns whether an API key is configured, plus the selected provider and
   * model, without ever exposing the key.
   *
   * @return A {@link CredentialInfo} describing the current configuration.
   */
  @AuraEnabled(cacheable=true)
  public static CredentialInfo getCredentialInfo() {
    CredentialInfo info = new CredentialInfo();
    openAICreds__c setting = openAICreds__c.getInstance(SETTING_NAME);
    info.hasKey = setting != null && String.isNotBlank(setting.API_Key__c);
    info.provider = setting == null ? null : setting.Provider__c;
    info.model = setting == null ? null : setting.Model__c;
    info.tokenBudget = setting == null ? null : setting.Token_Budget__c;

    Decimal used = 0;
    for (AggregateResult ar : [
      SELECT SUM(Total_Tokens__c) total
      FROM Assistant_Usage_Log__c
      WITH USER_MODE
    ]) {
      Object sum = ar.get('total');
      used = sum == null ? 0 : (Decimal) sum;
    }
    info.tokensUsed = used;
    if (info.tokenBudget != null) {
      info.creditsLeft = info.tokenBudget - used;
    }
    return info;
  }

  /**
   * Stores (creates or updates) the API credentials in the custom setting.
   *
   * @param provider One of: openai, anthropic, gemini.
   * @param apiKey The provider API key to store.
   * @param model Optional model override.
   * @param tokenBudget Optional token allowance used to compute credits left.
   */
  @AuraEnabled
  public static void saveCredentials(
    String provider,
    String apiKey,
    String model,
    Decimal tokenBudget
  ) {
    if (String.isBlank(provider)) {
      throw new AuraHandledException('Please choose a provider.');
    }
    openAICreds__c setting = openAICreds__c.getInstance(SETTING_NAME);
    Boolean hasExistingKey =
      setting != null && String.isNotBlank(setting.API_Key__c);
    // A key is only required the first time; later saves (e.g. switching model)
    // may leave it blank to keep the stored key.
    if (String.isBlank(apiKey) && !hasExistingKey) {
      throw new AuraHandledException('An API key is required.');
    }
    try {
      if (setting == null) {
        setting = new openAICreds__c(Name = SETTING_NAME);
      }
      setting.Provider__c = provider.trim().toLowerCase();
      if (String.isNotBlank(apiKey)) {
        setting.API_Key__c = apiKey.trim();
      }
      setting.Model__c = String.isBlank(model) ? null : model.trim();
      setting.Token_Budget__c = tokenBudget;
      upsert setting;
    } catch (Exception e) {
      throw new AuraHandledException(
        'Could not save your settings: ' + e.getMessage()
      );
    }
  }

  /**
   * Runs a user request through the configured AI provider using function
   * calling and returns the model's final answer.
   *
   * @param userMessage The user's natural-language request.
   * @param history Prior conversation turns (oldest first) for context.
   * @return The assistant's response text plus token usage.
   */
  @AuraEnabled
  public static LLMService.LLMResult processRequest(
    String userMessage,
    List<LLMService.ChatTurn> history
  ) {
    openAICreds__c setting = openAICreds__c.getInstance(SETTING_NAME);
    if (setting == null || String.isBlank(setting.API_Key__c)) {
      throw new AuraHandledException(
        'No API key is configured. Add your API key first.'
      );
    }
    try {
      LLMService.LLMResult result = LLMService.run(
        setting.Provider__c,
        setting.API_Key__c,
        setting.Model__c,
        userMessage,
        history
      );
      logUsage(result, userMessage);
      return result;
    } catch (AssistantException e) {
      throw new AuraHandledException(e.getMessage());
    } catch (Exception e) {
      throw new AuraHandledException(
        'The request could not be completed: ' + e.getMessage()
      );
    }
  }

  /**
   * Persists a usage record (provider, model, token counts) for the request.
   * Best-effort: a logging failure never blocks the user's response.
   *
   * @param result The completed LLM result.
   * @param userMessage The original request, stored truncated for reference.
   */
  private static void logUsage(
    LLMService.LLMResult result,
    String userMessage
  ) {
    try {
      Assistant_Usage_Log__c log = new Assistant_Usage_Log__c(
        Provider__c = result.provider,
        Model__c = result.model,
        Prompt_Tokens__c = result.promptTokens,
        Completion_Tokens__c = result.completionTokens,
        Total_Tokens__c = result.totalTokens,
        User_Prompt__c = userMessage != null &&
          userMessage.length() > 255
          ? userMessage.substring(0, 255)
          : userMessage
      );
      insert as user log;
    } catch (Exception e) {
      // Logging is telemetry only — swallow so the chat response is unaffected.
    }
  }
}

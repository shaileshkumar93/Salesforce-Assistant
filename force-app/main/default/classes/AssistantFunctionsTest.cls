@isTest
private class AssistantFunctionsTest {
    @isTest
    static void getWeatherReturnsSummary() {
        Test.setMock(HttpCalloutMock.class, new AssistantWeatherMock());
        Test.startTest();
        String result = AssistantFunctions.getWeather('London');
        Test.stopTest();
        System.assert(result.contains('London'), 'Expected the place name in the summary.');
        System.assert(result.contains('12.3'), 'Expected the temperature in the summary.');
        System.assert(result.contains('Overcast'), 'Expected the mapped weather description.');
    }

    @isTest
    static void getWeatherBlankLocation() {
        String result = AssistantFunctions.getWeather('   ');
        System.assert(result.startsWithIgnoreCase('Error'), 'Blank location should return an error string.');
    }

    @isTest
    static void getWeatherUnknownPlace() {
        Test.setMock(HttpCalloutMock.class, new AssistantWeatherMock(true, 200));
        Test.startTest();
        String result = AssistantFunctions.getWeather('Nowheresville');
        Test.stopTest();
        System.assert(result.contains('could be found'), 'Unknown place should be reported.');
    }

    @isTest
    static void getWeatherForecastError() {
        Test.setMock(HttpCalloutMock.class, new AssistantWeatherMock(false, 500));
        Test.startTest();
        String result = AssistantFunctions.getWeather('London');
        Test.stopTest();
        System.assert(result.contains('error'), 'Forecast error should be surfaced.');
    }

    @isTest
    static void getAccountInfoById() {
        Account acct = new Account(Name = 'Acme Corp', Type = 'Prospect', Industry = 'Technology', Phone = '555-1000');
        insert acct;
        Test.startTest();
        String result = AssistantFunctions.getAccountInfo(acct.Id);
        Test.stopTest();
        System.assert(result.contains('Acme Corp'), 'Expected the Account name.');
        System.assert(result.contains('Technology'), 'Expected the Industry.');
    }

    @isTest
    static void getAccountInfoByNameSingle() {
        insert new Account(Name = 'Globex Unique', Type = 'Prospect', Industry = 'Manufacturing');
        Test.startTest();
        String result = AssistantFunctions.getAccountInfo('Globex Unique');
        Test.stopTest();
        System.assert(result.contains('Globex Unique'), 'Expected the matched Account.');
    }

    @isTest
    static void getAccountInfoByNameMultiple() {
        insert new List<Account>{
            new Account(Name = 'Shared Name A', Type = 'Prospect'),
            new Account(Name = 'Shared Name B', Type = 'Prospect')
        };
        Test.startTest();
        String result = AssistantFunctions.getAccountInfo('Shared Name');
        Test.stopTest();
        System.assert(result.contains('Multiple Accounts'), 'Expected a disambiguation prompt.');
    }

    @isTest
    static void collectsStructuredAccount() {
        insert new Account(Name = 'Structured Co', Type = 'Prospect', Industry = 'Retail', Phone = '555-2000');
        AssistantFunctions.resetCollectedAccounts();
        Test.startTest();
        AssistantFunctions.getAccountInfo('Structured Co');
        Test.stopTest();
        List<AssistantFunctions.AccountCard> cards = AssistantFunctions.getCollectedAccounts();
        System.assertEquals(1, cards.size(), 'A structured card should be captured.');
        System.assertEquals('Structured Co', cards[0].name);
        System.assert(!cards[0].fields.isEmpty(), 'Card should have field/value rows.');
    }

    @isTest
    static void listAccountsBuildsTable() {
        insert new List<Account>{
            new Account(Name = 'List A', Type = 'Prospect', Industry = 'Tech'),
            new Account(Name = 'List B', Type = 'Customer', Phone = '555-0001'),
            new Account(Name = 'List C', Type = 'Prospect')
        };
        AssistantFunctions.resetCollectedAccounts();
        Test.startTest();
        String summary = AssistantFunctions.listAccounts(2);
        Test.stopTest();
        System.assert(summary.contains('Listed 2'), 'Should respect the limit of 2.');
        AssistantFunctions.AccountTable table = AssistantFunctions.getCollectedTable();
        System.assertNotEquals(null, table, 'A table should be captured.');
        System.assertEquals(5, table.columns.size(), 'Expected five columns.');
        System.assertEquals(2, table.rows.size(), 'Expected two rows for a limit of 2.');
        System.assertEquals(5, table.rows[0].cells.size(), 'Each row should have five cells.');
    }

    @isTest
    static void listAccountsDefaultsAndClamps() {
        insert new Account(Name = 'Only One', Type = 'Prospect');
        AssistantFunctions.resetCollectedAccounts();
        // null -> default 10, but only one Account exists.
        String summary = AssistantFunctions.listAccounts(null);
        System.assert(summary.contains('Listed 1'), 'Default should return available Accounts.');
    }

    @isTest
    static void listAccountsEmpty() {
        AssistantFunctions.resetCollectedAccounts();
        String summary = AssistantFunctions.listAccounts(5);
        System.assert(summary.contains('no Accounts'), 'Empty result should be reported.');
        System.assertEquals(null, AssistantFunctions.getCollectedTable());
    }

    @isTest
    static void getAccountInfoNotFound() {
        String result = AssistantFunctions.getAccountInfo('No Such Account Xyz');
        System.assert(result.contains('No Account'), 'Expected a not-found message.');
    }

    @isTest
    static void getAccountInfoBlank() {
        String result = AssistantFunctions.getAccountInfo(null);
        System.assert(result.startsWithIgnoreCase('Error'), 'Blank input should return an error string.');
    }

    @isTest
    static void executeRoutesFunctions() {
        insert new Account(Name = 'Routed Account', Type = 'Prospect');
        String accountResult = AssistantFunctions.execute(
            'get_account_info', new Map<String, Object>{ 'nameOrId' => 'Routed Account' }
        );
        System.assert(accountResult.contains('Routed Account'), 'execute should route to getAccountInfo.');

        String unknown = AssistantFunctions.execute('nonexistent', null);
        System.assert(unknown.contains('unknown function'), 'Unknown function should be reported.');
    }
}

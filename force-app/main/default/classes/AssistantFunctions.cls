/**
 * Implements the concrete actions that the LLM can invoke through function
 * calling. Each public method maps 1:1 to a tool exposed to the model and
 * returns a short, human-readable string that is fed back to the model so it
 * can compose a final answer.
 *
 * Tools:
 *  - get_weather(location)      -> current weather for a place (Open-Meteo, free)
 *  - get_account_info(nameOrId) -> details for a Salesforce Account
 */
public with sharing class AssistantFunctions {
    private static final String GEOCODE_ENDPOINT = 'https://geocoding-api.open-meteo.com/v1/search';
    private static final String FORECAST_ENDPOINT = 'https://api.open-meteo.com/v1/forecast';
    private static final Integer CALLOUT_TIMEOUT_MS = 20000;

    // Structured Account results captured during the current transaction so the
    // UI can render them as a table (the model still receives the text summary).
    private static List<AccountCard> collectedAccounts = new List<AccountCard>();
    private static AccountTable collectedTable;

    /** A row in the multi-Account list table. */
    public class AccountRow {
        @AuraEnabled
        public String recordId;
        @AuraEnabled
        public List<String> cells = new List<String>();
    }

    /** A multi-row table for listing several Accounts (columns + rows). */
    public class AccountTable {
        @AuraEnabled
        public List<String> columns = new List<String>();
        @AuraEnabled
        public List<AccountRow> rows = new List<AccountRow>();
    }

    /** A single field/value pair for the Account table. */
    public class AccountField {
        @AuraEnabled
        public String label;
        @AuraEnabled
        public String value;

        public AccountField(String label, String value) {
            this.label = label;
            this.value = value;
        }
    }

    /** A structured Account result for tabular display in the LWC. */
    public class AccountCard {
        @AuraEnabled
        public String name;
        @AuraEnabled
        public String recordId;
        @AuraEnabled
        public List<AccountField> fields = new List<AccountField>();
    }

    /** Clears any Account results captured earlier in the transaction. */
    public static void resetCollectedAccounts() {
        collectedAccounts = new List<AccountCard>();
        collectedTable = null;
    }

    /** Returns single-Account cards captured during tool execution this transaction. */
    public static List<AccountCard> getCollectedAccounts() {
        return collectedAccounts;
    }

    /** Returns the multi-Account list table captured this transaction, if any. */
    public static AccountTable getCollectedTable() {
        return collectedTable;
    }

    /**
     * Routes a tool call from the LLM to the matching Apex method.
     *
     * @param functionName The tool name requested by the model.
     * @param arguments Parsed arguments supplied by the model.
     * @return A human-readable result string to return to the model.
     */
    public static String execute(String functionName, Map<String, Object> arguments) {
        Map<String, Object> safeArgs = arguments == null ? new Map<String, Object>() : arguments;
        if (functionName == 'get_weather') {
            return getWeather(String.valueOf(safeArgs.get('location')));
        }
        if (functionName == 'get_account_info') {
            return getAccountInfo(String.valueOf(safeArgs.get('nameOrId')));
        }
        if (functionName == 'list_accounts') {
            return listAccounts(toIntArg(safeArgs.get('limit')));
        }
        return 'Error: unknown function "' + functionName + '".';
    }

    /**
     * Lists Salesforce Accounts (ordered by name) up to the requested limit and
     * captures them as a table for the UI.
     *
     * @param requested How many Accounts to return; clamped to 1-200 (defaults to 10).
     * @return A short text summary for the model.
     */
    public static String listAccounts(Integer requested) {
        Integer count = (requested == null || requested < 1) ? 10 : Math.min(requested, 200);
        List<Account> accounts = [
            SELECT Id, Name, Type, Industry, Phone, BillingCity
            FROM Account
            WITH USER_MODE
            ORDER BY Name
            LIMIT :count
        ];
        if (accounts.isEmpty()) {
            return 'There are no Accounts to list.';
        }
        AccountTable table = new AccountTable();
        table.columns = new List<String>{ 'Name', 'Type', 'Industry', 'Phone', 'City' };
        for (Account acct : accounts) {
            AccountRow row = new AccountRow();
            row.recordId = acct.Id;
            row.cells = new List<String>{
                dash(acct.Name),
                dash(acct.Type),
                dash(acct.Industry),
                dash(acct.Phone),
                dash(acct.BillingCity)
            };
            table.rows.add(row);
        }
        collectedTable = table;
        return 'Listed ' + accounts.size() + ' Account(s), shown to the user in a table.';
    }

    /**
     * Returns the current weather for a location by geocoding the place name and
     * reading the current conditions from Open-Meteo (no API key required).
     *
     * @param location A city or place name, e.g. "London" or "San Francisco".
     * @return A short weather summary, or an explanatory message on failure.
     */
    public static String getWeather(String location) {
        if (String.isBlank(location)) {
            return 'Error: no location was provided for the weather lookup.';
        }
        try {
            Map<String, Object> place = geocode(location);
            if (place == null) {
                return 'No location named "' + location + '" could be found.';
            }
            Decimal latitude = toDecimal(place.get('latitude'));
            Decimal longitude = toDecimal(place.get('longitude'));
            String resolvedName = String.valueOf(place.get('name'));
            String country = String.valueOf(place.get('country'));

            HttpResponse response = doGet(
                FORECAST_ENDPOINT +
                '?latitude=' + latitude +
                '&longitude=' + longitude +
                '&current=temperature_2m,relative_humidity_2m,apparent_temperature,wind_speed_10m,weather_code'
            );
            if (response.getStatusCode() != 200) {
                return 'The weather service returned an error (HTTP ' + response.getStatusCode() + ').';
            }
            Map<String, Object> body = (Map<String, Object>) JSON.deserializeUntyped(response.getBody());
            Map<String, Object> current = (Map<String, Object>) body.get('current');
            if (current == null) {
                return 'No current weather data is available for ' + resolvedName + '.';
            }
            String condition = describeWeatherCode(toInteger(current.get('weather_code')));
            return 'Current weather in ' + resolvedName +
                (String.isBlank(country) ? '' : ', ' + country) + ': ' +
                condition + ', ' +
                toDecimal(current.get('temperature_2m')) + '°C (feels like ' +
                toDecimal(current.get('apparent_temperature')) + '°C), humidity ' +
                toInteger(current.get('relative_humidity_2m')) + '%, wind ' +
                toDecimal(current.get('wind_speed_10m')) + ' km/h.';
        } catch (Exception e) {
            return 'The weather lookup failed: ' + e.getMessage();
        }
    }

    /**
     * Returns key details for a Salesforce Account matched by Id or by name.
     *
     * @param nameOrId A 15/18-char Account Id or a full/partial Account name.
     * @return A summary of the matched Account, or an explanatory message.
     */
    public static String getAccountInfo(String nameOrId) {
        if (String.isBlank(nameOrId)) {
            return 'Error: no Account name or Id was provided.';
        }
        String trimmed = nameOrId.trim();
        List<Account> accounts;
        if (isValidId(trimmed)) {
            accounts = [
                SELECT Id, Name, Type, Industry, Phone, Website, AnnualRevenue,
                       NumberOfEmployees, BillingCity, BillingCountry, Owner.Name
                FROM Account
                WHERE Id = :((Id) trimmed)
                WITH USER_MODE
                LIMIT 1
            ];
        } else {
            String likeValue = '%' + trimmed + '%';
            accounts = [
                SELECT Id, Name, Type, Industry, Phone, Website, AnnualRevenue,
                       NumberOfEmployees, BillingCity, BillingCountry, Owner.Name
                FROM Account
                WHERE Name LIKE :likeValue
                WITH USER_MODE
                ORDER BY Name
                LIMIT 5
            ];
        }

        if (accounts.isEmpty()) {
            return 'No Account matching "' + trimmed + '" was found.';
        }
        if (accounts.size() > 1) {
            List<String> names = new List<String>();
            for (Account acct : accounts) {
                names.add(acct.Name + ' (' + acct.Id + ')');
            }
            return 'Multiple Accounts match "' + trimmed + '". Ask the user which one: ' +
                String.join(names, '; ') + '.';
        }
        collectedAccounts.add(buildCard(accounts[0]));
        return describeAccount(accounts[0]);
    }

    private static AccountCard buildCard(Account acct) {
        AccountCard card = new AccountCard();
        card.name = acct.Name;
        card.recordId = acct.Id;
        addField(card, 'Name', acct.Name);
        addField(card, 'Type', acct.Type);
        addField(card, 'Industry', acct.Industry);
        addField(card, 'Phone', acct.Phone);
        addField(card, 'Website', acct.Website);
        addField(card, 'Annual Revenue', acct.AnnualRevenue == null ? null : String.valueOf(acct.AnnualRevenue));
        addField(card, 'Employees', acct.NumberOfEmployees == null ? null : String.valueOf(acct.NumberOfEmployees));
        String city = String.isBlank(acct.BillingCity) ? '' : acct.BillingCity;
        String country = String.isBlank(acct.BillingCountry) ? '' : acct.BillingCountry;
        addField(card, 'Billing Location', String.join(new List<String>{ city, country }, ' ').trim());
        addField(card, 'Owner', acct.Owner == null ? null : acct.Owner.Name);
        return card;
    }

    private static void addField(AccountCard card, String label, String value) {
        if (String.isNotBlank(value)) {
            card.fields.add(new AccountField(label, value));
        }
    }

    // ---------------------------------------------------------------------
    // Helpers
    // ---------------------------------------------------------------------

    private static Map<String, Object> geocode(String location) {
        HttpResponse response = doGet(
            GEOCODE_ENDPOINT + '?count=1&name=' + EncodingUtil.urlEncode(location, 'UTF-8')
        );
        if (response.getStatusCode() != 200) {
            throw new AssistantException('Geocoding service returned HTTP ' + response.getStatusCode() + '.');
        }
        Map<String, Object> body = (Map<String, Object>) JSON.deserializeUntyped(response.getBody());
        List<Object> results = (List<Object>) body.get('results');
        if (results == null || results.isEmpty()) {
            return null;
        }
        return (Map<String, Object>) results[0];
    }

    private static String describeAccount(Account acct) {
        List<String> parts = new List<String>();
        parts.add('Name: ' + acct.Name);
        parts.add('Id: ' + acct.Id);
        if (String.isNotBlank(acct.Type)) {
            parts.add('Type: ' + acct.Type);
        }
        if (String.isNotBlank(acct.Industry)) {
            parts.add('Industry: ' + acct.Industry);
        }
        if (String.isNotBlank(acct.Phone)) {
            parts.add('Phone: ' + acct.Phone);
        }
        if (String.isNotBlank(acct.Website)) {
            parts.add('Website: ' + acct.Website);
        }
        if (acct.AnnualRevenue != null) {
            parts.add('Annual Revenue: ' + acct.AnnualRevenue);
        }
        if (acct.NumberOfEmployees != null) {
            parts.add('Employees: ' + acct.NumberOfEmployees);
        }
        String city = String.isBlank(acct.BillingCity) ? '' : acct.BillingCity;
        String country = String.isBlank(acct.BillingCountry) ? '' : acct.BillingCountry;
        if (String.isNotBlank(city) || String.isNotBlank(country)) {
            parts.add('Billing Location: ' + String.join(new List<String>{ city, country }, ' ').trim());
        }
        if (acct.Owner != null && String.isNotBlank(acct.Owner.Name)) {
            parts.add('Owner: ' + acct.Owner.Name);
        }
        return String.join(parts, ', ') + '.';
    }

    private static HttpResponse doGet(String endpoint) {
        HttpRequest request = new HttpRequest();
        request.setEndpoint(endpoint);
        request.setMethod('GET');
        request.setTimeout(CALLOUT_TIMEOUT_MS);
        return new Http().send(request);
    }

    private static Boolean isValidId(String value) {
        return Pattern.matches('[a-zA-Z0-9]{15}|[a-zA-Z0-9]{18}', value);
    }

    private static String dash(String value) {
        return String.isBlank(value) ? '—' : value;
    }

    private static Integer toIntArg(Object value) {
        if (value == null) {
            return null;
        }
        try {
            return Integer.valueOf(Decimal.valueOf(String.valueOf(value)).round());
        } catch (Exception e) {
            return null;
        }
    }

    private static Decimal toDecimal(Object value) {
        return value == null ? null : Decimal.valueOf(String.valueOf(value));
    }

    private static Integer toInteger(Object value) {
        return value == null ? null : Integer.valueOf(Decimal.valueOf(String.valueOf(value)).round());
    }

    private static String describeWeatherCode(Integer code) {
        if (code == null) {
            return 'Unknown conditions';
        }
        Map<Integer, String> codes = new Map<Integer, String>{
            0 => 'Clear sky',
            1 => 'Mainly clear',
            2 => 'Partly cloudy',
            3 => 'Overcast',
            45 => 'Fog',
            48 => 'Depositing rime fog',
            51 => 'Light drizzle',
            53 => 'Moderate drizzle',
            55 => 'Dense drizzle',
            61 => 'Slight rain',
            63 => 'Moderate rain',
            65 => 'Heavy rain',
            71 => 'Slight snow',
            73 => 'Moderate snow',
            75 => 'Heavy snow',
            80 => 'Rain showers',
            81 => 'Moderate rain showers',
            82 => 'Violent rain showers',
            95 => 'Thunderstorm',
            96 => 'Thunderstorm with slight hail',
            99 => 'Thunderstorm with heavy hail'
        };
        return codes.containsKey(code) ? codes.get(code) : 'Weather code ' + code;
    }
}

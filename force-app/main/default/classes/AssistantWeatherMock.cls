/**
 * HttpCalloutMock for the Open-Meteo geocoding and forecast endpoints used by
 * {@link AssistantFunctions}. Routes responses by endpoint.
 */
@isTest
public class AssistantWeatherMock implements HttpCalloutMock {
    private Boolean geocodeEmpty;
    private Integer forecastStatus;

    public AssistantWeatherMock() {
        this(false, 200);
    }

    public AssistantWeatherMock(Boolean geocodeEmpty, Integer forecastStatus) {
        this.geocodeEmpty = geocodeEmpty;
        this.forecastStatus = forecastStatus;
    }

    public HttpResponse respond(HttpRequest request) {
        HttpResponse response = new HttpResponse();
        response.setHeader('Content-Type', 'application/json');
        response.setStatusCode(200);
        String endpoint = request.getEndpoint();

        if (endpoint.contains('geocoding-api')) {
            response.setBody(
                geocodeEmpty
                    ? '{"results":[]}'
                    : '{"results":[{"name":"London","latitude":51.5,"longitude":-0.12,"country":"United Kingdom"}]}'
            );
            return response;
        }

        // forecast
        response.setStatusCode(forecastStatus);
        response.setBody(
            '{"current":{"temperature_2m":12.3,"relative_humidity_2m":70,' +
            '"apparent_temperature":11.0,"wind_speed_10m":15.2,"weather_code":3}}'
        );
        return response;
    }
}

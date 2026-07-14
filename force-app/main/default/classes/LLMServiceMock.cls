/**
 * HttpCalloutMock for the three LLM providers. Simulates the two-phase
 * function-calling exchange: the first call returns a tool call (in TOOL mode),
 * and the follow-up call — detected by a provider-specific marker in the request
 * body — returns the final text answer.
 *
 * Modes: TOOL (tool call then final text), NOTOOL (text immediately),
 * ERROR (HTTP 400).
 */
@isTest
public class LLMServiceMock implements HttpCalloutMock {
    public String provider;
    public String mode;

    public LLMServiceMock(String provider, String mode) {
        this.provider = provider;
        this.mode = mode;
    }

    public HttpResponse respond(HttpRequest request) {
        HttpResponse response = new HttpResponse();
        response.setHeader('Content-Type', 'application/json');

        if (mode == 'ERROR') {
            response.setStatusCode(400);
            response.setBody('{"error":{"message":"bad request"}}');
            return response;
        }

        response.setStatusCode(200);
        String body = request.getBody();

        if (provider == 'openai') {
            response.setBody(openAiBody(body));
        } else if (provider == 'anthropic') {
            response.setBody(anthropicBody(body));
        } else {
            response.setBody(geminiBody(body));
        }
        return response;
    }

    private static final String OPENAI_USAGE = ',"usage":{"prompt_tokens":100,"completion_tokens":20,"total_tokens":120}';
    private static final String ANTHROPIC_USAGE = ',"usage":{"input_tokens":100,"output_tokens":20}';
    private static final String GEMINI_USAGE = ',"usageMetadata":{"promptTokenCount":100,"candidatesTokenCount":20,"totalTokenCount":120}';

    private String openAiBody(String requestBody) {
        if (mode == 'NOTOOL') {
            return '{"choices":[{"message":{"role":"assistant","content":"Hello there!"}}]' + OPENAI_USAGE + '}';
        }
        Boolean isSecond = requestBody.contains('"role":"tool"');
        if (mode == 'LIST') {
            if (isSecond) {
                return '{"choices":[{"message":{"role":"assistant","content":"Here are the accounts."}}]' + OPENAI_USAGE + '}';
            }
            return '{"choices":[{"message":{"role":"assistant","content":null,"tool_calls":' +
                '[{"id":"call_1","type":"function","function":' +
                '{"name":"list_accounts","arguments":"{\\"limit\\":2}"}}]}}]' + OPENAI_USAGE + '}';
        }
        if (isSecond) {
            return '{"choices":[{"message":{"role":"assistant","content":"Acme is a great account."}}]' + OPENAI_USAGE + '}';
        }
        return '{"choices":[{"message":{"role":"assistant","content":null,"tool_calls":' +
            '[{"id":"call_1","type":"function","function":' +
            '{"name":"get_account_info","arguments":"{\\"nameOrId\\":\\"Acme\\"}"}}]}}]' + OPENAI_USAGE + '}';
    }

    private String anthropicBody(String requestBody) {
        if (mode == 'NOTOOL') {
            return '{"content":[{"type":"text","text":"Hello there!"}],"stop_reason":"end_turn"' + ANTHROPIC_USAGE + '}';
        }
        Boolean isSecond = requestBody.contains('tool_result');
        if (mode == 'LIST') {
            if (isSecond) {
                return '{"content":[{"type":"text","text":"Here are the accounts."}],"stop_reason":"end_turn"' + ANTHROPIC_USAGE + '}';
            }
            return '{"content":[{"type":"tool_use","id":"tu_1","name":"list_accounts",' +
                '"input":{"limit":2}}],"stop_reason":"tool_use"' + ANTHROPIC_USAGE + '}';
        }
        if (isSecond) {
            return '{"content":[{"type":"text","text":"Acme is a great account."}],"stop_reason":"end_turn"' + ANTHROPIC_USAGE + '}';
        }
        return '{"content":[{"type":"tool_use","id":"tu_1","name":"get_account_info",' +
            '"input":{"nameOrId":"Acme"}}],"stop_reason":"tool_use"' + ANTHROPIC_USAGE + '}';
    }

    private String geminiBody(String requestBody) {
        if (mode == 'NOTOOL') {
            return '{"candidates":[{"content":{"parts":[{"text":"Hello there!"}]}}]' + GEMINI_USAGE + '}';
        }
        Boolean isSecond = requestBody.contains('functionResponse');
        if (mode == 'LIST') {
            if (isSecond) {
                return '{"candidates":[{"content":{"role":"model","parts":[{"text":"Here are the accounts."}]}}]' + GEMINI_USAGE + '}';
            }
            return '{"candidates":[{"content":{"role":"model","parts":' +
                '[{"functionCall":{"name":"list_accounts","args":{"limit":2}}}]}}]' + GEMINI_USAGE + '}';
        }
        if (isSecond) {
            return '{"candidates":[{"content":{"role":"model","parts":[{"text":"Acme is a great account."}]}}]' + GEMINI_USAGE + '}';
        }
        return '{"candidates":[{"content":{"role":"model","parts":' +
            '[{"functionCall":{"name":"get_account_info","args":{"nameOrId":"Acme"}}}]}}]' + GEMINI_USAGE + '}';
    }
}

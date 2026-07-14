# Salesforce Assistant

An AI chat assistant that lives inside Salesforce. Users type a request in plain
English and the assistant uses **LLM function calling** to decide what to do —
fetch live weather, look up a Salesforce Account, or list Accounts — then renders
the answer, a data table, and live token/credit usage.

Bring your own API key for **OpenAI**, **Anthropic (Claude)**, or **Google
Gemini**; the key is stored server‑side and never leaves Apex.

---

## Highlights

- 🧠 **Real function calling** across three providers (OpenAI, Claude, Gemini) behind one shared tool schema.
- 🔌 **Bring‑your‑own‑key** — pick a provider, paste a key, optionally choose a model. Stored in a protected custom setting.
- 🛠️ **Built‑in tools** — current weather, single‑Account lookup, and multi‑Account listing, all rendered as clean tables.
- 📊 **Token & credit tracking** — every request's usage is shown live and logged to a custom object; set a token budget to see "credits left."
- 🎨 **Polished LWC UI** — gradient hero, provider tiles, chat bubbles, typing indicator, and light/dark theme support.
- ✅ **Fully tested** — 32 Apex tests with `HttpCalloutMock` coverage for all three providers.

---

## How it works

Every request is sent to the model together with the available tool definitions.
The model decides whether to call a tool; Apex executes it, feeds the result
back, and the model composes the final answer. That's two round‑trips per
request — the **tool round** and the **answer round** — and their token usage is
summed.

```mermaid
sequenceDiagram
  actor User
  participant LWC as sfAssistant (LWC)
  participant Ctrl as AssistantController
  participant Svc as LLMService
  participant AI as LLM Provider
  participant Fn as AssistantFunctions
  participant SF as Salesforce / Weather API

  User->>LWC: Type request & Send
  LWC->>Ctrl: processRequest(userMessage)
  Ctrl->>Ctrl: read key + model from openAICreds__c
  Ctrl->>Svc: run(provider, key, model, message)
  Note over Svc,AI: Round 1 — tool round
  Svc->>AI: message + tool definitions
  AI-->>Svc: tool call (e.g. list_accounts, limit = 5)
  Svc->>Fn: execute(toolName, args)
  Fn->>SF: SOQL query / HTTP callout
  SF-->>Fn: data
  Fn-->>Svc: text summary (+ structured accounts)
  Note over Svc,AI: Round 2 — answer round
  Svc->>AI: tool result
  AI-->>Svc: final answer + token usage
  Svc-->>Ctrl: LLMResult(reply, tokens, model, accounts, table)
  Ctrl->>SF: insert Assistant_Usage_Log__c
  Ctrl-->>LWC: reply + usage + account table
  LWC-->>User: render bubble · table · tokens · credits left
```

### Architecture

```mermaid
flowchart LR
  U([User]) --> LWC["sfAssistant (LWC)"]
  LWC -- processRequest --> CTRL[AssistantController]
  CTRL -- read key --> CS[("openAICreds__c")]
  CTRL -- run --> SVC[LLMService]
  SVC <-- message / result --> LLM{{"OpenAI · Claude · Gemini"}}
  SVC -- execute --> FN[AssistantFunctions]
  FN -- SOQL --> ACC[("Account")]
  FN -- callout --> WX{{"Open-Meteo"}}
  CTRL -- log usage --> LOG[("Assistant_Usage_Log__c")]
```

---

## Available tools

The model automatically chooses one of these (or none). If it's missing input —
a city, an Account name, or a count for "all accounts" — it asks you first
instead of guessing.

| Tool                         | What it does                                                                  | Result                                                      |
| ---------------------------- | ----------------------------------------------------------------------------- | ----------------------------------------------------------- |
| `get_weather(location)`      | Geocodes a place and reads current conditions from Open‑Meteo (free, no key). | Temperature, feels‑like, humidity, wind.                    |
| `get_account_info(nameOrId)` | Finds one Account by name or 15/18‑char Id.                                   | A detail table; asks you to disambiguate if several match.  |
| `list_accounts(limit)`       | Lists Accounts (1–200), ordered by name.                                      | A rows table; asks "how many?" when you say "all accounts." |

---

## Component reference

### Apex (`force-app/main/default/classes/`)

| Class                 | Role                                                                                                           |
| --------------------- | -------------------------------------------------------------------------------------------------------------- |
| `AssistantController` | `@AuraEnabled` entry points: read/save credentials, run a request, log usage.                                  |
| `LLMService`          | The provider‑agnostic function‑calling loop (OpenAI, Anthropic, Gemini request/response shapes).               |
| `AssistantFunctions`  | The tool implementations (`get_weather`, `get_account_info`, `list_accounts`) + structured results for the UI. |
| `AssistantException`  | Domain exception for credential/callout/tool failures.                                                         |
| `*Test` + `*Mock`     | 32 tests; `LLMServiceMock` / `AssistantWeatherMock` simulate the external APIs.                                |

### Lightning Web Component (`force-app/main/default/lwc/sfAssistant/`)

The two‑screen UI: a setup screen (provider tiles, API key, model, token budget)
and a chat screen (message bubbles, account tables, token/credit indicators). It
sets its own workspace tab label via `lightning/platformWorkspaceApi`.

### Data model (`force-app/main/default/objects/`)

**`openAICreds__c`** — _protected_ list custom setting holding the credentials:

| Field             | Type      | Purpose                                           |
| ----------------- | --------- | ------------------------------------------------- |
| `Provider__c`     | Text(50)  | `openai`, `anthropic`, or `gemini`                |
| `API_Key__c`      | Text(255) | The provider API key                              |
| `Model__c`        | Text(100) | Optional model override                           |
| `Token_Budget__c` | Number    | Optional allowance for the "credits left" counter |

**`Assistant_Usage_Log__c`** — one record per request:
`Provider__c`, `Model__c`, `Prompt_Tokens__c`, `Completion_Tokens__c`,
`Total_Tokens__c`, `User_Prompt__c`.

### Other metadata

- **App / Tab** — a console‑navigation Lightning app **"Salesforce Assistant"** with an LWC tab.
- **Permission set** — `Salesforce_Assistant_Access` (tab visibility + usage‑log access).
- **Remote Site Settings** — OpenAI, Anthropic, Gemini, and Open‑Meteo (geocoding + forecast).

---

## Deploy it

**Prerequisites:** [Salesforce CLI](https://developer.salesforce.com/tools/salesforcecli), a Salesforce org, and (for the LLM) an API key from OpenAI, Anthropic, or Google AI Studio.

```bash
# 1. Authorize your org
sf org login web --alias myorg --set-default

# 2. Deploy the app and run its tests
sf project deploy start --source-dir force-app \
  --test-level RunSpecifiedTests \
  --tests AssistantControllerTest AssistantFunctionsTest LLMServiceTest

# 3. Grant yourself access
sf org assign permset --name Salesforce_Assistant_Access

# 4. Open the org
sf org open
```

Then in the org: **App Launcher → Salesforce Assistant**.

---

## Use it

1. On first load, pick a **provider**, paste its **API key**, optionally set a **model** and a **token budget**, and click **Connect & Start**.
2. Chat away. Try:
   - _"What's the weather in London?"_
   - _"Get account info for Acme"_
   - _"List all accounts"_ → it asks how many → _"10"_

**Default models** (used when you leave the Model field blank):

| Provider           | Default model      |
| ------------------ | ------------------ |
| OpenAI             | `gpt-4o-mini`      |
| Anthropic (Claude) | `claude-opus-4-8`  |
| Gemini             | `gemini-2.0-flash` |

---

## Extending it

To add a new tool:

1. Implement the method in `AssistantFunctions` and route it in `execute(...)`.
2. Add its schema + description to `LLMService` (it's added to all three providers' tool lists automatically).
3. If it returns records, capture them as structured data and render them in the LWC.

---

## Testing

```bash
# Apex
sf apex run test --test-level RunSpecifiedTests \
  --tests AssistantControllerTest AssistantFunctionsTest LLMServiceTest \
  --result-format human --code-coverage
```

All external calls are mocked, so the suite runs without hitting real APIs.

---

## Security notes

- The API key lives in a **protected** custom setting, so it isn't readable by code or reports outside this namespace — but custom settings are **not encrypted at rest**. For production, prefer **Named Credentials** or a protected Custom Metadata type.
- All Account access uses `WITH USER_MODE`, so users only see records they're allowed to.
- **"Credits left" is a self‑set token budget**, not your real provider dollar balance — OpenAI/Anthropic/Gemini don't expose an account balance through their public APIs with an API key.

---

## Notes & limitations

- The app uses **console navigation** so the LWC tab can set its own label via the Workspace API.
- Function calling makes **two provider round‑trips** per request; usage is summed across both.
- API version: **67.0**.

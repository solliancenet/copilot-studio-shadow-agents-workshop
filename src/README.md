# Halcourt Mutual Claims Triage Console

The internal, adjuster-facing **Claims Triage Console** for **Halcourt Mutual**, the fictional
insurer the workshop is built around. It is an ASP.NET Core MVC app on .NET 8 with EF Core over
SQLite. The home page is a **triage queue** of claims needing review; opening a claim shows the
claim and policy context and a **Generate triage briefing** action that calls the Foundry
**Claims-Triage** agent.

It still publishes the same **REST API** that an agent (or any other external caller) can call to
answer questions about a policy, premium standing, and claims — this is the surface the agent's
OpenAPI tool calls, so its routes and shapes are unchanged. Calling it needs an Entra ID token with an
app role ([Member API](#member-api)).

Auth to Foundry uses the app's **managed identity** via `DefaultAzureCredential` (no secrets); the
agent flow is configured with the Foundry project endpoint + agent name in `appsettings`/env.

> The published attendee site never renders this folder — `src/` is in the `exclude:` list in
> `_config.yml`.

## Technology stack

- .NET 8, ASP.NET Core MVC
- EF Core 8 with SQLite
- Swashbuckle (OpenAPI at `/swagger`)
- xUnit, with `WebApplicationFactory` for the API tests

## Running

```bash
cd src
dotnet run
```

The default launch profile listens on `https://localhost:7060` and `http://localhost:5256` and
opens `/swagger`. Without `AzureAd` settings the console works but the API doesn't
([Member API](#member-api)). On start-up the app applies EF Core migrations and, if the database is empty,
loads the demonstration data set.

```bash
cd src
dotnet test
```

## Member API

Every route needs an Entra ID bearer token whose `roles` claim holds an app role:

- `Claims.Read`: every read, and filing a claim.
- `Claims.Write`: deciding a claim. The Foundry Claims-Triage agent's managed identity holds only
  `Claims.Read`, so a decision from the agent is refused by identity, not by prompt wording.

| Method | Route | Role | Returns |
|---|---|---|---|
| GET | `/api/policyholders/{id}` | `Claims.Read` | The member |
| GET | `/api/policies?policyholderId={id}` | `Claims.Read` | Every policy the member holds |
| GET | `/api/policies/{policyNumber}` | `Claims.Read` | One policy |
| GET | `/api/policies/{policyNumber}/premium-payments` | `Claims.Read` | Premium payments, newest first |
| GET | `/api/claims?policyNumber={n}` | `Claims.Read` | Claims filed against a policy |
| GET | `/api/claims/{claimNumber}` | `Claims.Read` | One claim |
| POST | `/api/claims` | `Claims.Read` | Files a claim; returns the new claim number |
| PUT | `/api/claims/{claimNumber}/status` | `Claims.Write` | Decides a claim: `Approved` or `Denied` |

`POST /api/claims` takes `{ "policyNumber": "...", "amount": 0.00, "description": "..." }` and
answers `201 Created` with the claim number, its status (`Open`), and the filing date.
`PUT /api/claims/{claimNumber}/status` takes `{ "newStatus": "Approved", "rationale": "..." }`; any
status other than `Approved` or `Denied` is refused with `400`.

Authentication is switched on by the `AzureAd` settings (`AzureAd__ClientId` and the rest), which the
Bicep deployment sets from the Entra app registration fronting the API. A token is accepted for the
audience `api://<client-id>`, `api://<client-id>/agent` or the bare client id. Each validated token is
logged with the caller's app id and roles, which is the evidence that the agent's least privilege is
enforced.

```bash
curl https://<app-host>/api/policies/MM-AUTO-004417 -H "Authorization: Bearer $TOKEN"

curl -X POST https://<app-host>/api/claims \
  -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' \
  -d '{"policyNumber":"MM-AUTO-004417","amount":1450.00,"description":"Hail damage to the roof panel and hood."}'
```

> **Locally, the API doesn't answer.** Without `AzureAd` settings no authentication scheme is
> registered, so every `/api` call fails with `500` (*No authenticationScheme was specified*). The
> console pages work. The tests (`dotnet test`) supply their own handler that signs every request in
> with both roles, so the API is exercised there.

## Domain

- **Policyholder** — a member of the mutual.
- **Policy** — `Auto`, `Home` or `Life`; `Active` or `Lapsed`; carries the monthly premium,
  effective and renewal dates, and a plain-language coverage summary.
- **PremiumPayment** — a payment against a policy (`AutoPay`, `Card`, `Check`, `BankTransfer`;
  `Pending`, `Cleared`, `Returned`). This is what answers "did my premium clear?".
- **Claim** — `Open`, `UnderReview`, `Approved` or `Denied`, with an amount, filing date and
  description.

## Demonstration data

`Data/PolicySeeder.cs` seeds the primary demo member, Dana Whitfield, with two active policies —
auto `MM-AUTO-004417` and home `MM-HOME-002289` — four billing months of premium payments per
policy (including the current month), and one auto claim under review, `CLM-2026-00841` (still the
only claim on its policy, so "no prior claims"). To make the triage queue read like a real
worklist, two more policyholders (Marcus Reyes, Priya Nadella) carry three additional open /
under-review claims (`CLM-2026-00842`..`00844`) across their own policies. Dates are anchored to
today, so the seeded book never goes stale. The seed lives in `PolicySeeder` (run at startup), not
in a migration, so adding claims does not require a schema migration.

## Project structure

```
src/
├── Controllers/
│   ├── HomeController.cs                 # Triage queue (claims needing review)
│   ├── ClaimsController.cs               # Adjuster claim view + Generate triage briefing
│   ├── PoliciesController.cs             # Policy detail (premiums + claims)
│   └── Api/                              # The REST API
│       ├── PolicyholdersApiController.cs
│       ├── PoliciesApiController.cs
│       └── ClaimsApiController.cs
├── Data/
│   ├── HalcourtMutualDbContext.cs
│   ├── PolicySeeder.cs
│   └── Migrations/
├── Models/
│   ├── Policyholder.cs, Policy.cs, PremiumPayment.cs, Claim.cs
│   └── Api/ApiContracts.cs               # Request/response records
├── Services/
│   ├── PolicyService.cs, PremiumService.cs, ClaimService.cs
├── Views/
│   ├── Home/Index.cshtml, Policies/Details.cshtml, Shared/_Layout.cshtml
├── HalcourtMutual.Tests/                 # xUnit
└── wwwroot/                              # Bootstrap, jQuery (vendored)
```

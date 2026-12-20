# AWS Setup Guide – SAHAJ

This guide puts the whole product on AWS in **Mumbai (`ap-south-1`)** with one script. It takes about 45 minutes the first time, mostly installs plus waiting for CloudFront.

When it is done:

- The phone app talks to AWS instead of the laptop.
- Buyers open a CloudFront storefront.
- Anyone can install the app by scanning a QR code.

---

## What gets created

```text
 Phone app (Flutter)                      Buyer browser            Judge's phone camera
        │ HTTPS                                 │ HTTPS                     │ QR scan
        ▼                                       ▼                           ▼
 API Gateway HTTP API ──► ApiFunction ◄── CloudFront ── S3 web bucket: index.html, config.js,
  (throttled, CORS)       (Lambda)                      install.html (QR), app/SAHAJ.apk
                            │
     ┌──────────────────────┼──────────────────────────┬──────────────────────┐
     ▼                      ▼                          ▼                      ▼
 ImageEnhancer       CatalogAndPrice             AudioReadback          Step Functions
 Lambda (Pillow, or  Lambda → Amazon Bedrock     Lambda → Amazon Polly  (async path: + Amazon
 rembg container)    Nova Lite (listing in EN,   (voice summary MP3)    Transcribe for uploaded
                     HI + the artisan's language,                        voice notes)
                     fair price incl. labour days)
     └──────────────────────┴───────────┬──────────────┴──────────────────────┘
                                        ▼
                S3 media bucket (raw/, studio/, audio/, dispatch/)  +  DynamoDB ArtisanCatalog
                                        +  AWS Budgets cost alarm (email)
```

| AWS service | Used for |
|---|---|
| **API Gateway (HTTP API)** | All app and storefront routes: `/health /enhance-image /process /listings /listings/{id}/approve /storefront /orders /orders/{id}/dispatch /presign` |
| **Lambda** ×4 | API, studio photo, AI listing + price, voice read-back |
| **Amazon Bedrock – Nova Lite** | Looks at the photo and the artisan's answers. Writes an SEO listing in English, Hindi **and the artisan's own language** (any of the 22). Suggests a min / best / max price that covers material + labour days + margin. |
| **Amazon Polly** | Spoken summary of the listing (hi-IN / en-IN) |
| **Step Functions + Transcribe** | Async pipeline when a voice recording is uploaded instead of on-phone speech-to-text |
| **DynamoDB** (on-demand) | Products, orders (GPS + photo proof + India Post tracking), pricing reference rows |
| **S3** | Media (private, encrypted, raw uploads expire after 90 days) and the web bucket |
| **CloudFront** (OAC, private bucket) | Storefront, QR install page, APK download |
| **AWS Amplify Hosting** | The admin portal (`admin/`), deployed by `deploy.ps1` |
| **Amazon Cognito** | Admin sign-in. Only invited users in the `admins` group can use `/admin/*` (API Gateway JWT authorizer) |
| **SSM Parameter Store** | The Sarvam AI speech-to-text key, encrypted (SecureString) |
| **AWS Budgets** | Email when spend passes 80% of your monthly limit |
| **CloudWatch Logs** | Logs from every Lambda |

All of it is defined in [`template.yaml`](template.yaml) (AWS SAM). [`infra/deploy.ps1`](infra/deploy.ps1) runs everything.

**Cost:** everything is serverless and pay-per-use, so an idle stack costs close to nothing. Hackathon traffic usually stays inside the free tier plus a few dollars. The main per-use costs are Bedrock tokens (one listing is a few thousand tokens on Nova Lite), Polly characters and CloudFront downloads of the 36 MB APK. Set `-BudgetEmail` so you get warned. Check current prices on the AWS pricing pages.

---

## Step 1 – AWS account and a deploy user (10 min)

1. Sign in to the AWS console. Turn on **MFA for the root user** (IAM → Security recommendations).
2. Create a user for deploying. IAM → Users → **Create user** → name `artisan-deployer` → **Attach policies directly** → `AdministratorAccess`.
   - This is the simplest option for a hackathon. Delete the user afterwards.
3. Open the user → **Security credentials** → **Create access key** → *Command Line Interface (CLI)* → copy the key ID and secret.
   - Keep them out of chats and git.
4. Top-right region selector: choose **Asia Pacific (Mumbai) ap-south-1**.

## Step 2 – Install the tools on Windows (10 min)

Run each in PowerShell, then **open a new PowerShell window** so PATH refreshes.

```powershell
winget install Amazon.AWSCLI
```

```powershell
winget install Amazon.SAM-CLI
```

```powershell
winget install Python.Python.3.13
```

```powershell
winget install astral-sh.uv
```

Why each tool is needed:

- `sam build` needs **Python 3.13** on PATH, because the Lambdas use the `python3.13` runtime.
- `uv` draws the QR page.
- Flutter is already at `C:\src\flutter`.

Check the versions:

```powershell
aws --version; sam --version; python --version
```

Connect the CLI to your account. Paste the key ID and secret, enter region `ap-south-1`, and output `json`:

```powershell
aws configure
```

```powershell
aws sts get-caller-identity
```

The last command should print your account ID.

## Step 3 – Check Bedrock model access (2 min)

The app uses **Amazon Nova Lite** through the APAC cross-region inference profile `apac.amazon.nova-lite-v1:0`.

```powershell
aws bedrock list-inference-profiles --region ap-south-1 --query "inferenceProfileSummaries[?contains(inferenceProfileId,'nova-lite')].inferenceProfileId"
```

You should see `apac.amazon.nova-lite-v1:0`. Then confirm the account can actually call it: console → **Amazon Bedrock** (Mumbai) → **Playground → Chat** → pick *Amazon Nova Lite* → send "hello".

- If it asks you to request or enable model access, do that (Bedrock → *Model access*). Amazon models are usually approved immediately.
- If Nova Lite is not available to you, use another model you have access to. Re-run `deploy.ps1 -SkipApk -BedrockModelId <model-or-inference-profile-id>`.

## Step 4 – Deploy everything (15–20 min, one command)

From `C:\Users\rishi\OneDrive\Desktop\AWS hackathon`:

```powershell
.\artisan-vbm\infra\deploy.ps1 -BudgetEmail you@example.com -DemoArtisanPhone +919876543210
```

What it does, in order:

1. **`sam build` + `sam deploy`** creates the stack `artisan-vbm`. The first run takes 5–8 minutes, mostly CloudFront.
2. **Seeds DynamoDB.** It adds 7 pricing reference rows, one per app category, and 2 demo B2B orders (ONDC Delhi, GeM Lucknow). The orders go under `-DemoArtisanPhone`, so **log in to the app with that same mobile number** to see them.
3. **Builds the release APK** with the AWS API URL built in (`--dart-define=API_BASE_URL=…`), so the installed app works with no settings.
4. **Uploads the storefront, `config.js`, the APK and `install.html`** (QR code) to S3, and invalidates CloudFront.

At the end it prints:

```text
API (app server address) : https://xxxx.execute-api.ap-south-1.amazonaws.com
Buyer storefront         : https://dxxxx.cloudfront.net/
QR install page          : https://dxxxx.cloudfront.net/install.html
```

If you gave `-BudgetEmail`, AWS sends a subscription email. **Confirm it.**

Re-running is safe:

- Backend-only change: `deploy.ps1 -SkipApk`.
- Only re-upload the storefront or APK: `deploy.ps1 -SkipBuild`.

## Step 5 – Verify (5 min)

Check the API is up. It should return `{"status": "ok", ...}`:

```powershell
curl.exe https://xxxx.execute-api.ap-south-1.amazonaws.com/health
```

Check the demo orders were seeded:

```powershell
curl.exe -H "x-artisan-phone: +919876543210" https://xxxx.execute-api.ap-south-1.amazonaws.com/orders
```

1. Open the **QR install page** on the laptop and scan it with an Android phone. Install, allowing *Install unknown apps*.
2. In the app:
   - Choose a language and log in with the demo number.
   - **Add product**: take 7 photos, then **Fix light** (Lambda studio), answer the voice bot, then **Make my listing** (Bedrock).
   - The review screen shows the title **in your language**, the price range and the reason.
   - Approve it, then open the storefront URL. The product appears for buyers.
   - **Orders**: take a parcel photo, capture GPS, then **Send by India Post** (photo saved to S3, tracking ID to DynamoDB).
3. Where to look in the console:
   - **CloudWatch → Log groups** `/aws/lambda/artisan-vbm-*` shows each Lambda's log. The `aiSource` field on a product shows `bedrock` when Nova Lite wrote it.
   - **DynamoDB → Tables → artisan-vbm-ArtisanCatalog → Explore items** shows the stored products and orders.
   - **S3 → artisan-media-…** contains `raw/`, `studio/`, `audio/readback_*.mp3` and `dispatch/`.

### How a product upload flows on AWS

1. `POST /enhance-image` → ApiFunction → S3 `raw/` → ImageEnhancer Lambda → S3 `studio/` → the before/after shown in the app.
2. `POST /process` → ApiFunction (synchronous, about 5–15 s):
   - Reuses `studio/` (no second enhance).
   - CatalogAndPrice Lambda → **Bedrock Nova Lite** (photo + answers + labour days + pricing references from DynamoDB) → listing in EN / HI / local language + price.
   - AudioReadback Lambda → **Polly** MP3.
   - Saves the DynamoDB draft and returns it to the app.
3. If any AI step fails, the API still saves a usable draft with labour-aware pricing (`aiSource: rules`), so the demo never breaks.
4. Async path: when a client uploads a voice note (`/presign` → S3 `audio/`) and sends `audioKey`, `/process` starts **Step Functions**. That runs enhance ‖ **Transcribe**, then Bedrock, then Polly, then DynamoDB, and returns `202`.

## Step 5b – Admin portal (AWS Amplify + Cognito)

`deploy.ps1` publishes the admin portal to **AWS Amplify Hosting** and prints its address (`Admin portal (Amplify)`).

Invite yourself, or another admin. Cognito emails a temporary password, and you choose your own password at first sign-in:

```powershell
.\artisan-vbm\infra\create_admin.ps1 -Email admin@example.com
```

What admins can do:

- **Listings:** when an artisan approves a listing in the app, it joins the **Waiting for verification** queue. Only listings an admin marks **Verify** appear on the buyer storefront. **Reject** needs a reason, which is stored with the listing. Admins can also edit the title, price, category and description, or delete a listing.
- **Orders:** move an order through Received → Confirmed → Preparing → Ready for pickup → Shipped → Delivered, and add the India Post tracking ID. Each change is recorded with who made it.
- **Dashboard and Artisans:** counts, order value, and each artisan's products, orders and languages.

Security:

- `/admin/*` routes need a Cognito ID token from the `admins` group. API Gateway rejects anything else with 401, and the Lambda checks the group again.
- The portal renders artisan text as plain text, never as HTML.

## Step 6 (optional) – AI background removal with rembg

By default the studio photo uses Pillow: lighting correction plus a white 1024×1024 canvas. That needs no Docker. For true background cut-out, install **Docker Desktop**, start it, then run:

```powershell
.\artisan-vbm\infra\build_rembg_image.ps1 -BudgetEmail you@example.com
```

It builds `backend/image_enhancer/Dockerfile` with rembg + the u2netp model, pushes it to Amazon ECR, and redeploys with the container Lambda (3 GB memory).

The first request after a while can take 10–20 s (cold start). Tap the enhance button once before a demo to warm it up.

## Step 7 – Remove everything after the hackathon

The buckets must be empty before the stack can be deleted. These commands delete data permanently:

```powershell
$acct = aws sts get-caller-identity --query Account --output text
```

```powershell
aws s3 rm "s3://artisan-media-$acct-ap-south-1" --recursive
```

```powershell
aws s3 rm "s3://artisan-web-$acct-ap-south-1" --recursive
```

```powershell
sam delete --stack-name artisan-vbm --region ap-south-1
```

Then delete the `artisan-deployer` IAM user and its access key. If you ran Step 6, also delete the ECR repository `artisan-image-enhancer`.

---

## Troubleshooting

| Symptom | Fix |
|---|---|
| `sam build`: *Binary validation failed for python, searched for python3.13* | Install Python 3.13 (Step 2), open a new terminal, check `python --version`. |
| Python 3.13 installer cancelled / needs admin, or a broken `python3.13` shim (e.g. Chocolatey) | Install it per-user with no admin: `uv python install 3.13 --default --preview-features python-install-default`. `deploy.ps1` puts `%USERPROFILE%\.local\bin` first on PATH. |
| `sam deploy`: *Could not connect to the endpoint URL* while waiting | The network dropped while SAM was polling; CloudFormation keeps going. Check `aws cloudformation describe-stacks --stack-name artisan-vbm --query Stacks[0].StackStatus`; when it says `CREATE_COMPLETE`/`UPDATE_COMPLETE`, run `deploy.ps1 -SkipBuild` to finish seeding and uploads. |
| `sam build` fails installing Pillow/numpy | Re-run with Docker Desktop running: `sam build --use-container`, then `deploy.ps1 -SkipApk`. |
| Product title stays generic; `aiSource` is `rules` or `bedrock_fallback` | Check the CatalogAndPrice log in CloudWatch. `AccessDeniedException` means model access was not granted (Step 3). A *ValidationException on model id*: re-run with `-BedrockModelId` set to a model you have. |
| App shows "Offline mode" | The APK was built without the URL. Set **⋮ → Server address** to the `ApiUrl`, or re-run `deploy.ps1` (without `-SkipApk`). |
| `503`/timeout on the first enhance or listing | Cold start. Try again; it is fast after that. The HTTP API limit is 30 s. |
| Storefront or QR page shows *AccessDenied* right after deploy | CloudFront is still deploying (up to ~10 min). Retry. |
| Storefront shows sample products, not yours | Nothing is approved yet. Approve a draft in the app, or `config.js` is missing (re-run `deploy.ps1 -SkipBuild`). |
| No demo orders in the app | You logged in with a different number. Use `-DemoArtisanPhone`, or log in with `+919876543210`. |
| Images in the app stop loading after hours | Presigned S3 links last 1 h. Tap the refresh button or reopen the screen. |
| `deploy.ps1` cannot run: *running scripts is disabled* | `Set-ExecutionPolicy -Scope CurrentUser RemoteSigned`, or `powershell -ExecutionPolicy Bypass -File …\deploy.ps1`. |

## Before giving the app to real artisans (launch checklist)

1. **Release signing key (once):** run `infra\create_keystore.ps1` and type your own password. Back up `mobile\android\sahaj-release.jks` and `mobile\android\key.properties`. If they are lost, installed apps can never be updated. Phones that have a debug-signed test APK must uninstall SAHAJ once before installing the first release-signed one.
2. **Cost alarm:** deploy with `-BudgetEmail <your email>` and confirm the email AWS sends. Without it, nothing warns you if a bug or abuse runs up the bill.
3. **Privacy policy:** fill in the grievance-officer contact in `storefront\privacy.html` and have it reviewed (DPDP Act 2023). It is published at `<storefront>/privacy.html`; Play Store needs that URL.
4. **Admin accounts:** turn on MFA for admins (Cognito console → `artisan-vbm-admins` → Sign-in → MFA), and invite only the people who verify listings.
5. **Phone OTP:** still test mode (see Security notes). Anyone can register any mobile number until real SMS OTP is on.

Built-in protections: per-artisan daily limits on paid AI calls (`LIMIT_*_PER_DAY` in `handler.py`), the public storefront shows only buyer-facing fields, the table and media bucket are kept if the stack is deleted (`DeletionPolicy: Retain`), DynamoDB has 35-day point-in-time recovery, user pools have deletion protection, artisans can delete their account in the app, AWS builds are HTTPS-only, and installed apps show an **Update** banner when `deploy.ps1` publishes a newer build.

## Security notes (production next steps)

- **Artisan login (Amazon Cognito).** Artisans sign up and log in with mobile number + password (`POST /auth/signup`, `/auth/login`, `/auth/refresh`). The `artisans` user pool has no public sign-up: accounts are created only by the API Lambda. Every app route except `/health`, `/storefront` and `/auth/*` sits behind the `ArtisanCognito` JWT authorizer, and the Lambda takes the phone from the verified token. The `x-artisan-phone` header is ignored on AWS; only the laptop server (`local_server.py`) still uses it.
  - Tokens are kept in Android encrypted storage. ID tokens last 1 hour; refresh tokens last 30 days.
  - Admins can **block** an artisan from the portal (Artisans → open profile → Block). This disables the Cognito user, signs them out everywhere, and the API refuses their requests at once.
  - Forgotten password: an admin resets it in the Cognito console (`artisan-vbm-artisans` pool → user → Reset password), or with `aws cognito-idp admin-set-user-password`.
  - **Phone OTP is in test mode** (shown on screen). Real SMS OTP through Amazon SNS in India needs a DLT-registered sender ID and templates.
- API throttling is on (20 req/s, burst 50).
- **Aadhaar:** only the masked number is stored. Real e-KYC needs a UIDAI-licensed / DigiLocker provider, called from a Lambda.
- Both buckets are private; the web bucket is readable **only** through CloudFront (Origin Access Control). Media is reached only through 1-hour presigned URLs.
- Delete the AdministratorAccess deploy user after the event, or replace it with a least-privilege CI role.

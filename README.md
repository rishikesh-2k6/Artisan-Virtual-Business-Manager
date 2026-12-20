# SAHAJ – a voice-first AI business manager for Indian artisans

**Try it:** [Install the Android app](https://d1zgf66k2yorlq.cloudfront.net/install.html) · [Buyer storefront](https://d1zgf66k2yorlq.cloudfront.net/) · Admin portal (sign-in needed): https://main.d3q7zkw1dfe17h.amplifyapp.com
In the app choose **New account**; the phone OTP is in test mode and is shown on screen.

### Install the app – scan with your Android phone

<p align="center">
  <a href="https://d1zgf66k2yorlq.cloudfront.net/install.html"><img src="docs/sahaj-app-qr.png" alt="QR code to install the SAHAJ Android app" width="240"></a>
</p>

Scan the QR code with the phone camera, download the APK and allow **Install unknown apps** when Android asks.

## What problem does SAHAJ solve, and who is it for?

India has millions of handloom weavers, potters, wood and bamboo workers, embroiderers, metal-smiths and folk painters. Most of them are in villages and small towns, many read little or no English, and many are not comfortable typing. Their work is beautiful, but selling it online asks for things they rarely have:

- **Good product photos** – a product shot on a phone in a dim room, on a cluttered floor, does not sell.
- **A written listing** – a title, description, material and size, ideally in English and Hindi for buyers across India.
- **A fair price** – artisans often price only the raw material and forget their own days of work, or are underpaid by middlemen.
- **A way to reach buyers** – government and bulk buyers (ONDC, GeM, emporiums, wholesale) need a clean digital catalogue.
- **Trust and logistics** – buyers want to know the seller is a real artisan and that the parcel was really sent.

**SAHAJ** ("easy" / "natural" in many Indian languages) puts all of this into one Android app that an artisan can use **by voice, in their own language**:

1. **Pick a language** – 22 Indian languages + English. Every screen, every button and the voice bot change to it, and every screen can be read aloud.
2. **Sign up once** – name, mobile number, password, craft and an Aadhaar check (only the last 4 digits are kept). Logins are real accounts on Amazon Cognito.
3. **Photograph the product** from 7 guided angles. The phone checks each photo for darkness and blur before upload.
4. **"Fix light and background"** – the server cuts the product out of a plain background and evens the light, giving a clean studio-style photo on white.
5. **Talk to the voice bot** – it asks five questions (what is it, material, size, raw-material cost, days of work). The artisan answers by speaking; the speech is turned into text in their language.
6. **Get a ready listing and a fair price** – an AI model (Amazon Bedrock) writes a title and description in English, Hindi and the artisan's language, and suggests a minimum / best / maximum price that **includes the artisan's labour days**, not just material cost. The listing is read back aloud.
7. **Approve and sell** – an admin checks each listing (stops fake or poor listings) before it appears on the **buyer storefront**, which can also export an ONDC-style catalogue and be shared on WhatsApp.
8. **Fulfil orders** – for each order the app takes a parcel photo and live GPS location as **proof of dispatch**, then books it through India Post and gives a tracking ID.

**Who it is for:** rural and semi-urban artisans and artisan clusters (and the NGOs, SHGs and government craft programmes that support them), and on the other side, bulk and government buyers who want verified handmade products. An **admin portal** lets the supporting organisation verify listings, see every artisan's profile and products, manage order status, and block abusive accounts.

**Built for low literacy and low bandwidth:** big icon buttons, speak-aloud on every screen, voice answers instead of typing, photo checks done on the phone, and a server voice (Sarvam AI / Amazon Polly) for languages that Android phones cannot speak (Odia, Assamese, Manipuri, Maithili, Bodo, Santali).

## How SAHAJ uses AWS

The whole backend is **serverless on AWS in the Mumbai region (ap-south-1)** and is created from one template ([`template.yaml`](template.yaml)) with one command ([`infra/deploy.ps1`](infra/deploy.ps1)). An idle stack costs close to nothing.

### AWS services

| Service | What it does in SAHAJ |
|---|---|
| **Amazon API Gateway** (HTTP API) | The app's REST API, with throttling and CORS. JWT authorizers check every request. |
| **AWS Lambda** (Python 3.13) | All business logic: the app API, photo enhancement, AI listing + price, audio read-back, admin API. |
| **Amazon Bedrock** (Amazon Nova Lite) | Writes the product title and description in English, Hindi and the artisan's language, and reasons out a fair price range from material cost, days of work and craft. |
| **Amazon Polly** | Reads the listing back to the artisan, and is the server voice for Maithili, Bodo and Santali. |
| **Amazon Transcribe** | Speech-to-text path in the Step Functions pipeline for supported Indian languages. |
| **AWS Step Functions** | Orchestrates the asynchronous pipeline: enhance photo → transcribe voice → generate listing → read-back audio. |
| **Amazon Cognito** | Two user pools: **artisans** (mobile number + password, 30-day sessions, block/unblock) and **admins** (invited only, `admins` group). |
| **Amazon DynamoDB** | Single-table store for artisan profiles, products, orders, price references and daily usage limits. Encrypted, point-in-time recovery on. |
| **Amazon S3** | Private media bucket (raw photos, studio photos, audio) reached only through expiring presigned URLs; a second bucket hosts the website. |
| **Amazon CloudFront** | Serves the buyer storefront, the privacy policy, the APK download and the QR install page (bucket reachable only through Origin Access Control). |
| **AWS Amplify Hosting** | Hosts the admin portal. |
| **AWS Systems Manager Parameter Store** | Holds the speech-API key as an encrypted SecureString (never in code or Lambda settings). |
| **AWS IAM** | A separate, scoped role per function (e.g. the API may only manage users in the artisan pool). |
| **AWS CloudFormation** | Creates and updates every resource above from the SAM template; data stores are kept if the stack is deleted. |
| **AWS Budgets** | Monthly cost alarm by email. |
| **Amazon CloudWatch Logs** | Logs from every Lambda (keys and passwords are never logged). |
| **Amazon ECR** (optional) | Container image for the heavier background-removal enhancer (rembg). |

### AWS open source

| Tool | How it is used |
|---|---|
| **AWS SAM** (Serverless Application Model – CLI and transform) | `template.yaml` defines the API, functions, state machine and events; `sam build` / `sam deploy` build and ship the stack. |
| **AWS SDK for Python (Boto3 / Botocore)** | Every Lambda talks to Bedrock, Polly, DynamoDB, S3, Cognito, Step Functions, SSM and Lambda through Boto3. |
| **AWS CLI v2** | Used by `deploy.ps1` to upload the storefront, APK and admin portal, invalidate CloudFront, start Amplify deployments, seed DynamoDB and store the SSM key. |
| **AWS CloudFormation Linter (cfn-lint)** | Checks `template.yaml` before every deploy. |
| **Amazon States Language** | The Step Functions workflow is defined in [`infra/step_functions.asl.json`](infra/step_functions.asl.json). |
| **AWS Lambda base images** (`public.ecr.aws/lambda/python`) | Base of the optional container image for the rembg photo enhancer. |

### Request flow

```text
Android app (Flutter) ──HTTPS + Cognito token──► API Gateway ──► Lambda (app API)
                                                        │
        ┌──────────────┬──────────────┬─────────────────┼───────────────┬──────────────┐
        ▼              ▼              ▼                 ▼               ▼              ▼
  Lambda: photo    Bedrock        Polly /          DynamoDB          S3 media     Step Functions
  enhancer        (Nova Lite)    Sarvam voice     (profiles,       (photos,      (async pipeline,
                  listing+price                    products,        audio)        Transcribe)
                                                   orders)
Buyers ──► CloudFront ──► storefront (only admin-verified products, no personal data)
Admins ──► Amplify portal ──Cognito (admins)──► API Gateway /admin/* ──► Lambda
```

Other services: **Sarvam AI** for speech-to-text in Indian languages and for Odia / Assamese / Manipuri voice; **Flutter** for the Android app.

---

## Project layout

```text
artisan-vbm/
├── mobile/                  Flutter app – open THIS folder in Android Studio
│   ├── lib/main.dart        start-up: language → log in / sign up (Cognito) → home
│   ├── lib/screens/         language, login, home (4 tiles), capture (3 steps), review, catalog, b2b, orders
│   ├── lib/services/        app state + i18n, voice (STT/TTS), photo quality, Aadhaar check, API client
│   ├── assets/i18n/*.json   23 translation files (en is the master, 183 keys each)
│   └── test/                unit + widget tests (flutter test)
├── backend/api/
│   ├── local_server.py      zero-setup local API on port 8000 (use for the demo)
│   └── handler.py           same API as an AWS Lambda (API Gateway HTTP API)
├── backend/image_enhancer/  studio photo (Pillow, optional rembg) – Docker Lambda on AWS
├── backend/catalog_and_price/  Bedrock Nova Lite listing + price
├── backend/audio_readback/  Polly read-back
├── template.yaml            AWS SAM: the whole AWS stack (see AWS_SETUP.md)
├── infra/                   deploy.ps1 (one-command AWS deploy), build_rembg_image.ps1, Step Functions ASL, make_install_page.py
├── admin/                   admin portal (AWS Amplify + Cognito): verify listings, orders, artisans
└── storefront/index.html    web storefront for buyers
```

---

## 0. What you need (one time, ~30 min)

The paths below are the ones already set up on this laptop.

| Tool | Where / how |
|---|---|
| Flutter 3.47+ | `C:\src\flutter` (add `C:\src\flutter\bin` to PATH) |
| Android Studio | with the **Flutter** and **Dart** plugins (Settings → Plugins) |
| Android SDK | `C:\Users\rishi\AppData\Local\Android\sdk` (platform 36/37, build-tools 36) |
| JDK 17–21 | bundled with Android Studio (or Temurin 21) |
| uv (Python runner) | `winget install astral-sh.uv` |

Accept the Android SDK licences once. Type `y` for each one:

```powershell
C:\src\flutter\bin\flutter.bat doctor --android-licenses
```

Check that everything is ready. Android toolchain and Android Studio should have green ticks; the Visual Studio warning can be ignored because it is only for Windows desktop builds.

```powershell
C:\src\flutter\bin\flutter.bat doctor
```

---

## 1. Start the backend (keep this window open)

From `C:\Users\rishi\OneDrive\Desktop\AWS hackathon`:

```powershell
uv run --python 3.12 --with boto3 --with pillow --with numpy --with qrcode --with sarvamai python .\artisan-vbm\backend\api\local_server.py
```

It prints three addresses:

- `http://localhost:8000` is the API. The **emulator** reaches it as `http://10.0.2.2:8000`, which is the app's default.
- `http://localhost:8000/storefront-ui` is the buyer storefront.
- `http://<laptop-wifi-ip>:8000/install` is the **QR code page** for installing the app on phones.

Optional: to call the real Amazon Bedrock Nova Lite model, set `$env:USE_REAL_BEDROCK = "1"` before starting. You also need AWS credentials for `ap-south-1`.

---

## 2. Run the app from Android Studio

1. **File → Open** → `artisan-vbm\mobile`. If asked for the Flutter SDK, choose `C:\src\flutter`.
2. Wait for "Gradle sync" and "pub get" to finish. If they don't run, open the Terminal tab and run `flutter pub get`.
3. **Device Manager** → start an emulator (Pixel, API 34+). Or plug in a phone with **USB debugging** on.
4. Choose the device in the toolbar and press **Run ▶**. The first build takes about 3–5 minutes.

**Real phone over USB:** run `adb reverse tcp:8000 tcp:8000` in the Terminal. Then in the app, go to **⋮ menu → Server address** and enter `http://127.0.0.1:8000`.

**Real phone over Wi-Fi:** put the phone on the same Wi-Fi as the laptop. In the app, set the Server address to `http://<laptop-wifi-ip>:8000`. The `/install` page shows this address.

**Voice in local languages:** on the phone, go to Settings → *Google* → *Voice / Speech* and download offline speech for the language. Also install the **Google Speech Services** voice data for text-to-speech. If a language has no speech engine, the bot falls back to a related language. For example, Maithili, Dogri, Bodo, Santali and Sanskrit fall back to Hindi, and Manipuri and Assamese fall back to Bengali. The typing box always works.

---

## 3. Build the APK and "download by QR"

```powershell
cd artisan-vbm\mobile
C:\src\flutter\bin\flutter.bat build apk --release --target-platform android-arm,android-arm64
```

- The output is `mobile\build\app\outputs\flutter-apk\app-release.apk`, about 36 MB.
- With the backend running, open `http://localhost:8000/install` on the laptop. It switches to the laptop's Wi-Fi IP and shows a **QR code**.
- Scan it with the phone camera, download the APK, and allow **Install unknown apps**.
- For a QR code that works anywhere, upload the APK to S3 or GitHub Releases and make a QR code of that link. The `/install` page code shows how (`_install_page`).

Without a release key the APK is signed with the debug key, which is fine for testing. Before giving the app to real users, create a release key once with `infra\create_keystore.ps1` (see AWS_SETUP.md, launch checklist).

---

## 4. Demo script (about 5 minutes)

1. **Language:** tap **தமிழ்** (or any language). The app speaks a confirmation, and every screen is now in Tamil. The 🌐 button on each screen switches language at any time.
2. **New account** (later: **Log in** with mobile number + password):
   - Enter a name, a 10-digit mobile number and a password (8+ characters, letters and numbers).
   - Enter a test Aadhaar number, e.g. `2341 2341 2346`. It is checked with the Verhoeff checksum. A typo is rejected.
   - Choose the craft, tick consent, and tap **Send OTP**. In test mode the OTP is shown on screen.
   - Tap **Create my account**. Only the last 4 Aadhaar digits are stored. The login lasts 30 days.
3. **Home** shows four large tiles, each with a 🔊 button that reads it aloud.
4. **Add new product:**
   - Step 1: take 7 guided angles. A red tile means "too dark" or "blurry"; tap it to retake. In debug builds, **Use sample photos** fills the slots for testing.
   - Step 2: tap **Fix light & background** to see before/after. Pick the category.
   - Step 3: the bot *speaks* five questions. Tap the big mic and answer in your language, or type.
   - Tap **Create my product listing**.
5. **Review:** the price advice shows minimum, best and maximum. The price includes the days of work. Tap **Listen**, choose a price, and tap **Approve and sell**. On AWS the listing then shows **Waiting for check** until an admin verifies it in the admin portal.
6. **My products:** filter by category chips.
7. **Bulk buyers:** shows the storefront link card, WhatsApp share, and ONDC / GeM / wholesale buyer cards with **Send my products**.
8. **Orders & India Post:**
   - Take a parcel photo and capture live GPS (with a map link).
   - **Send by India Post** is enabled only when both are present. It returns an `EP…IN` tracking ID.
   - **Track parcel** opens the India Post tracking site.
9. Open `http://localhost:8000/storefront-ui` to show the buyer view of approved products.

---

## 5. Tests

```powershell
cd artisan-vbm\mobile
C:\src\flutter\bin\flutter.bat analyze
C:\src\flutter\bin\flutter.bat test
```

The tests cover:

- Aadhaar checksum and masking.
- Indian mobile numbers.
- Spoken numbers in Devanagari and Tamil digits.
- Dark and blurry photo detection.
- That all 23 language files have exactly the same keys and placeholders.
- That the first screen shows the language picker.

---

## 6. Deploy the full AWS stack

Follow **[AWS_SETUP.md](AWS_SETUP.md)**. After installing the AWS CLI, SAM and Python 3.13, and running `aws configure`, one command builds and deploys everything:

```powershell
.\artisan-vbm\infra\deploy.ps1 -BudgetEmail you@example.com
```

It creates API Gateway, Lambda, Bedrock Nova Lite, Polly, Step Functions + Transcribe, Cognito, DynamoDB, S3, CloudFront and a budget alarm, all from [`template.yaml`](template.yaml). It then seeds demo data, builds the APK pointing at AWS, and publishes the storefront plus a QR install page on CloudFront.

It also deploys the **admin portal** (`admin/`) to **AWS Amplify Hosting**, with Amazon Cognito sign-in. Admins verify listings before buyers can see them, and manage orders and artisans. Invite an admin with `infra\create_admin.ps1 -Email <email>` (see AWS_SETUP.md, Step 5b).

---

## Known limits

- **Aadhaar:** the app does an offline checksum and stores only the last 4 digits. Real e-KYC needs a UIDAI-licensed or DigiLocker provider, and that call belongs on the server.
- **Login:** artisans have real accounts (Amazon Cognito: mobile number + password, 30-day sessions). The phone-number **OTP is in test mode** (shown on screen) because SMS in India needs a DLT-registered sender. Production: send it with Amazon SNS.
- **Bhashini:** the UI uses the 22 Bhashini languages, and speech uses the phone's Google engines. Calling the Bhashini ULCA translation/ASR APIs needs a registered user ID and API key. The hook point is `/process` in the backend.
- **Translations:** these were written without native-speaker review. Hindi, Bengali, Telugu, Marathi, Tamil, Urdu, Gujarati, Kannada, Odia, Malayalam and Punjabi are solid. **Santali (Devanagari), Manipuri (Bengali script), Bodo, Dogri, Kashmiri, Konkani, Maithili, Sindhi and Sanskrit** need a native speaker to check them. Santali and Manipuri use those scripts so the fallback voice can read them aloud.
- **India Post:** the booking ID is generated locally in India Post's `EP…IN` format. A real pickup needs India Post's business API (DOP) credentials.

## Troubleshooting

| Problem | Fix |
|---|---|
| "Android licences not accepted" | `flutter doctor --android-licenses` |
| App shows "Offline mode" | The backend is not running, or the server address is wrong (emulator `10.0.2.2:8000`, USB `127.0.0.1:8000` + `adb reverse`, Wi-Fi laptop IP). Windows Firewall: allow Python on private networks. |
| Mic button says unavailable | Allow the microphone permission. Install Google app / Speech Services on the emulator image (use a "Google Play" system image). |
| Gradle build is slow or fails at first | Run `flutter clean`, then **Run** again. Don't open `mobile/android` on its own; open `mobile`. |
| Warning about the Kotlin Gradle Plugin (flutter_tts) | This is only a warning; the build still succeeds. |

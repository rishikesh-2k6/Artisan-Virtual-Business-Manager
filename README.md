# SAHAJ – AI business platform for Indian artisans (SIH 2026 · PS #90 · AWS + Flutter)

A voice-first Android app for rural artisans who may not read well:

- Choose one of **22 Indian languages + English** (Bhashini language set). The choice shows on every screen.
- Verify **once** with Aadhaar and craft occupation.
- Photograph a product from **7 guided angles**. The app checks each photo for lighting and blur on the phone.
- Turn the photos into a **studio image**.
- Answer a **voice bot** in your own language (description, material, size, cost, days of work).
- Get an AI listing with **fair price advice**.
- Publish to **ONDC / GeM / B2B buyers**.
- Ship orders with **live GPS + photo proof** through **India Post**.

```text
artisan-vbm/
├── mobile/                  Flutter app – open THIS folder in Android Studio
│   ├── lib/main.dart        start-up: language → log in / sign up (Cognito) → home
│   ├── lib/screens/         language, login, home (4 tiles), capture (3 steps), review, catalog, b2b, orders
│   ├── lib/services/        app state + i18n, voice (STT/TTS), photo quality, Aadhaar check, API client
│   ├── assets/i18n/*.json   23 translation files (en is the master, 159 keys each)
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

## 3. Build the APK and "download by QR" (the PS asks for this)

```powershell
cd artisan-vbm\mobile
C:\src\flutter\bin\flutter.bat build apk --release --target-platform android-arm,android-arm64
```

- The output is `mobile\build\app\outputs\flutter-apk\app-release.apk`, about 36 MB.
- With the backend running, open `http://localhost:8000/install` on the laptop. It switches to the laptop's Wi-Fi IP and shows a **QR code**.
- Scan it with the phone camera, download the APK, and allow **Install unknown apps**.
- For a QR code that works anywhere, upload the APK to S3 or GitHub Releases and make a QR code of that link. The `/install` page code shows how (`_install_page`).

The release build is signed with the debug key, which is fine for a demo. For the Play Store, add a keystore in `android/app/build.gradle.kts`.

---

## 4. Demo script (about 5 minutes)

1. **Language:** tap **தமிழ்** (or any language). The app speaks a confirmation, and every screen is now in Tamil. The 🌐 button on each screen switches language at any time.
2. **One-time verification:**
   - Enter a name and a 10-digit mobile number.
   - Enter a test Aadhaar number, e.g. `2341 2341 2346`. It is checked with the Verhoeff checksum. A typo is rejected.
   - Choose the occupation, tick consent, and tap **Send OTP**. In test mode the OTP is shown on screen.
   - Tap **Verify**. Only the masked Aadhaar (`XXXX XXXX 2346`) is stored. On the next launch the app goes straight to the home page.
3. **Home** shows four large tiles, each with a 🔊 button that reads it aloud.
4. **Add new product:**
   - Step 1: take 7 guided angles. A red tile means "too dark" or "blurry"; tap it to retake. To demo without a camera, use **Use sample photos**.
   - Step 2: tap **Fix light & background** to see before/after. Pick the category.
   - Step 3: the bot *speaks* five questions. Tap the big mic and answer in your language, or type.
   - Tap **Create my product listing**.
5. **Review:** the price advice shows minimum, best and maximum. The price includes the days of work. Tap **Listen**, choose a price, and tap **Approve & sell**.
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

It creates API Gateway, Lambda, Bedrock Nova Lite, Polly, Step Functions + Transcribe, DynamoDB, S3, CloudFront and a budget alarm, all from [`template.yaml`](template.yaml). It then seeds demo data, builds the APK pointing at AWS, and publishes the storefront plus a QR install page on CloudFront.

It also deploys the **admin portal** (`admin/`) to **AWS Amplify Hosting**, with Amazon Cognito sign-in. Admins verify listings before buyers can see them, and manage orders and artisans. Invite an admin with `infra\create_admin.ps1 -Email <email>` (see AWS_SETUP.md, Step 5b).

---

## Honest limits (say these if judges ask)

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

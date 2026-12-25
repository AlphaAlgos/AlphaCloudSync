# توقيع الكود (Code Signing) — لماذا يحجب Windows التطبيق وكيف نصلحه نهائياً

> **المرجع المرتبط:** `build/build-release.ps1` · `build/build-installer.ps1` · `build/Sign-Artifact.ps1` · `SECURITY.md`

---

## 1) المشكلة كما ظهرت فعلياً

```
Smart App Control blocked an app that may be unsafe
We blocked C:\Users\<USER>\AppData\Local\AlphaCloudSync\app\AlphaCloudSync.exe
because we could not verify its publisher to confirm it was safe to run.
```

**السبب الجذري:** ملف `AlphaCloudSync.exe` غير موقّع (Unsigned)، و**Smart App Control (SAC)** يعمل في وضع **الإنفاذ (Enforcement)** على الجهاز
(`HKLM\SYSTEM\CurrentControlSet\Control\CI\Policy\VerifiedAndReputablePolicyState = 1`).

وفق توثيق مايكروسوفت الرسمي، SAC يسمح بتشغيل الملف فقط في حالتين:

1. أن تكون مايكروسوفت لديها **بصمة سمعة (App Intelligence)** للملف، أو
2. أن يكون الملف **موقّعاً بشهادة صادرة من جهة تصديق (CA) داخل برنامج الجذور الموثوقة لمايكروسوفت** (Microsoft Trusted Root Program).

أي ملف جديد غير موقّع ⇒ **محجوب دائماً**. ولا توجد قائمة استثناءات (Allowlist) في SAC، ولا يمكن إضافة الجهاز أو المجلد كاستثناء.

> ⚠️ **مهم:** الشهادة **الذاتية (Self-Signed)** لا تُحل المشكلة، لأن جذرها ليس داخل Trusted Root Program لمايكروسوفت.
> أيضاً إضافة الشهادة إلى `Trusted Root` / `Trusted Publishers` محلياً **لا تُغيّر قرار SAC**.

> 🔁 **تكرار المشكلة:** كل عملية بناء جديدة تُنتج ملفاً ببصمة SHA-256 جديدة ⇒ SAC يعتبره ملفاً مجهولاً ويحجبه من جديد. لذلك الترقيع اليدوي غير مجدٍ؛ الحل هو التوقيع.

---

## 2) حلول فورية (للجهاز الحالي فقط — بدون شهادة)

### الخيار (أ) — تشغيل التطبيق عبر سكربت PowerShell مباشرةً ✅ (تم التحقق منه)

الـ Launcher (`AlphaCloudSync.exe`) ما هو إلا غلاف يستدعي `powershell.exe -ExecutionPolicy Bypass -File AlphaCloudSync.ps1`،
و`powershell.exe` نفسه موقّع من مايكروسوفت ⇒ SAC لا يحجبه.

```powershell
# واجهة رسومية
powershell -NoProfile -ExecutionPolicy Bypass -File "$env:LOCALAPPDATA\AlphaCloudSync\runtime\v1.2.11\src\AlphaCloudSync.ps1" -Action GUI

# فحص الحالة (تم تنفيذه بنجاح: APP=AlphaCloudSync v1.2.11 / ENGINE=rclone v1.76.0)
powershell -NoProfile -ExecutionPolicy Bypass -File "$env:LOCALAPPDATA\AlphaCloudSync\runtime\v1.2.11\src\AlphaCloudSync.ps1" -Action Status
```

> ملاحظة: هذه طريقة تشغيل مؤقتة للتطوير، وليست حلاً للنشر للعملاء.

### الخيار (ب) — إطفاء Smart App Control

`Settings → Privacy & security → Windows Security → App & browser control → Smart App Control → Off` ثم إعادة تشغيل الجهاز.

> ⛔ **تحذير صريح:** إطفاء SAC **لا رجعة فيه** — إعادة تشغيله تتطلب إعادة تثبيت/تصفير Windows.
> لا يُنصح به إلا كخيار شخصي للمطوّر على جهاز التطوير، ولا يُعالج مشكلة المستخدمين النهائيين إطلاقاً.

---

## 3) الحل الدائم: شهادة توقيع كود (Code Signing Certificate)

| الخيار | التكلفة | ملاحظات |
| :--- | :--- | :--- |
| **SignPath Foundation** (مجاني لمشاريع المفتوح المصدر) | 0$ | الأنسب لنا: `AlphaCloudSync` مفتوح المصدر بترخيص MIT على `github.com/AlphaAlgos/AlphaCloudSync`. يحتاج تقديم طلب انضمام، والتوقيع يتم داخل CI عبر SignPath. الشهادة صادرة من CA عام ⇒ SAC يسمح بها. |
| **Azure Artifact Signing** (Microsoft) | ~10$ شهرياً (خطة Basic، حتى 5,000 توقيع/شهر) | شهادة مُدارة داخل HSM، بدون توكن. يحتاج اشتراك Azure + توثيق هوية (Identity Validation). |
| **شهادة OV Code Signing** (Sectigo / SSL.com / DigiCert / GlobalSign) | ~130–400$ سنوياً | المفتاح الخاص إلزامي على توكن أجهزة أو HSM سحابي (متطلب CA/B Forum منذ 2023). |
| **شهادة EV Code Signing** | ~300–600$ سنوياً | أسرع في بناء سمعة SmartScreen، لكنها ليست شرطاً لاجتياز SAC. |
| ~~شهادة ذاتية (Self-Signed)~~ | 0$ | ❌ **لا تعمل مع SAC ولا مع SmartScreen** — للتجربة المحلية فقط. |

**التوصية:** البدء بطلب **SignPath Foundation** (مجاني ومناسب لطبيعة المشروع)، والانتقال إلى **Azure Artifact Signing** إذا احتجنا توقيعاً كاملاً داخل سكربتات البناء المحلية.

---

## 4) التوقيع بعد الحصول على الشهادة (البُنية جاهزة داخل المستودع)

تم تجهيز مسار توقيع موحّد في `build/Sign-Artifact.ps1` ويستخدمه البناء والتثبيت معاً:

```powershell
# توقيع الـ EXE المحمول + حزمة التثبيت في أمر واحد
.\build\build-installer.ps1 -SignCertThumbprint "<THUMBPRINT>"

# أو عبر متغير بيئة دائم
$env:ALPHACLOUDSYNC_CERT_THUMBPRINT = "<THUMBPRINT>"
.\build\build-release.ps1
```

آلية العمل داخل `Sign-Artifact.ps1`:

1. يتحقق من وجود الشهادة في `Cert:\CurrentUser\My` أو `Cert:\LocalMachine\My` ومن صلاحيتها الزمنية.
2. يحاول أولاً `signtool.exe` (يدعم التوكنات وHSM السحابي + طابع زمني RFC 3161).
3. إذا لم يكن `signtool.exe` مثبتاً (لا يوجد Windows SDK)، يتحول تلقائياً إلى `Set-AuthenticodeSignature` المدمج في PowerShell.
4. يتحقق من التوقيع فعلياً عبر `Get-AuthenticodeSignature` ويفشل البناء إذا لم تكن الحالة `Valid`.

بدون شهادة، البناء يظل يعمل لكنه يُصدر تحذيراً واضحاً بأن SAC سيحجب الملف.

---

## 5) تحقق سريع بعد التوقيع

```powershell
Get-AuthenticodeSignature .\dist\AlphaCloudSync.exe | Format-List Status, StatusMessage, SignerCertificate
# المطلوب: Status = Valid
```

```powershell
Get-AuthenticodeSignature .\dist\AlphaCloudSync-Setup-x64.exe | Format-List Status
```

بعد التوقيع يجب أن يعمل الملف على أي جهاز يعمل عليه SAC في وضع الإنفاذ، لأن الشهادة صادرة من CA داخل Trusted Root Program.

---

## 6) بديل مؤقت للمستخدمين النهائيين (بدون شهادة)

حتى يتم التوقيع، يُنصح بتوثيق المسار اليدوي في `README` و`SECURITY.md`:

1. التحقق من البصمة عبر `SHA256SUMS.txt`.
2. تشغيل الملف، وعند ظهور رسالة SAC: الضغط على **Okay**، ثم إطفاء SAC يدوياً من إعدادات Windows Security (مع توضيح أنه إجراء لا رجعة فيه)، أو
3. إرسال الملف لمراجعة مايكروسوفت عبر [Microsoft File Submission](https://www.microsoft.com/en-us/wdsi/filesubmission) لبناء سمعة — مسار بطيء ولا يُعتمد عليه كحل أساسي.

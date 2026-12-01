# OtoCPR Local AI Chat

Tab **AI Chat** memakai Gemma 4 dan LiteRT-LM di perangkat. Impor model sekali, lalu percakapan dan pencarian ringkasan rujukan dapat berjalan offline. Aplikasi tidak mengirim pertanyaan ke layanan AI cloud atau mengambil context dari log pribadi.

## Model yang disiapkan untuk proyek

- File dari folder workspace `0-artifacts` adalah `gemma-4-text-only.litertlm` (2.255.690.576 byte).
- SHA-256 file workspace adalah `598f4bdd38bc693d937a5081a9d4d713c17357c27307544db68b4da2fd5f0f8f`.
- SHA-256 dan ukuran file workspace cocok dengan metadata distribusi text-only komunitas. Model resmi dan benchmark Google memakai bundle berbeda. [File model komunitas](https://huggingface.co/developerabu/gemma-4-e2b-text-only-litertlm/tree/main) · [Bundle resmi Google](https://huggingface.co/litert-community/gemma-4-E2B-it-litert-lm)
- Model tidak dibundel di APK atau Git. Aplikasi menyalinnya ke penyimpanan privatnya. Sediakan ruang untuk file sumber dan salinan aplikasi selama impor.

## Menjalankan

1. Jalankan aplikasi Flutter pada Android atau Windows x64.
2. Di Android, salin `gemma-4-text-only.litertlm` ke folder **Download** terlebih dahulu. Di Windows, gunakan file dari workspace.
3. Buka **AI Chat → Pilih file model**. Pilih file dan tunggu impor selesai.
4. Coba pertanyaan seperti **Apa saja data telemetry OtoCPR?** atau **Apa perbedaan Pediatric BLS dan resusitasi neonatal?**.
5. Buka **Rujukan** untuk membaca ringkasan tanpa internet. Tombol **Buka sumber** membuka publikasi aslinya saat perangkat terhubung.

Untuk memasukkan file ke Android melalui ADB setelah USB atau Wireless debugging tersambung, jalankan dari folder workspace **DESPRO**.

```powershell
& 'C:\Android\Sdk\platform-tools\adb.exe' push '.\0-artifacts\gemma-4-text-only.litertlm' /sdcard/Download/
```

Runtime dimuat saat pertama kali menjawab, menggunakan CPU dengan konteks awal 2.048 token. Panjang keluaran dibatasi 360 token per jawaban. Laju dan konsumsi RAM bergantung pada perangkat dan isi pertanyaan. Runtime Android ini ditujukan untuk Android 11 ke atas.

## Rujukan chat

- AHA/AAP **Pediatric Basic Life Support 2025** untuk cakupan bayi dan anak, kualitas kompresi, dan ventilasi. [Pedoman](https://cpr.heart.org/en/resuscitation-science/cpr-and-ecc-guidelines/pediatric-basic-life-support)
- AHA/AAP **Neonatal Resuscitation 2025** untuk membedakan resusitasi saat lahir dari Pediatric BLS. [Pedoman](https://cpr.heart.org/en/resuscitation-science/cpr-and-ecc-guidelines/neonatal-resuscitation/)
- AHA/AAP **Pediatric Advanced Life Support 2025** untuk lingkup pelatihan dan penanganan lanjutan. [Pedoman](https://cpr.heart.org/en/resuscitation-science/cpr-and-ecc-guidelines/pediatric-advanced-life-support)
- ILCOR **Starting CPR (ABC vs CAB)** untuk konteks bukti tentang urutan memulai resusitasi anak. [CoSTR](https://costr.ilcor.org/document/starting-cpr-abc-vs-cab-pls-4070-02-tf-sr)
- AHA **2025 CPR & ECC Algorithms** untuk diagram berdasarkan usia, jenis penolong, dan situasi. [Diagram resmi](https://cpr.heart.org/en/resuscitation-science/cpr-and-ecc-guidelines/algorithms)
- **Studi simulasi kompresi mekanis pediatrik** untuk contoh uji kelayakan pada manekin. [Studi primer](https://pubmed.ncbi.nlm.nih.gov/35446221/)
- ILCOR **Defining Chest Compression Components** untuk batas pengukuran kedalaman kompresi. [Scoping review](https://costr.ilcor.org/document/bls-2501-defining-chest-compression-components)
- Kementerian Kesehatan RI **PSC 119** untuk rujukan tanggap darurat medis Indonesia. [PSC 119](https://kemkes.go.id/id/layanan/psc-119)
- Dokumentasi firmware proyek untuk format telemetry, pairing BLE, dan Wokwi. [Firmware OtoCPR](../Firmware/README.md)

Ringkasan dikurasi di [local_ai_references.dart](../lib/services/local_ai_references.dart). Aplikasi memilih rujukan dari pertanyaan dan memasukkannya ke konteks model. Tautan per jawaban menunjukkan rujukan yang diberikan ke model. Chat dibuat untuk edukasi dan evaluasi prototipe, dan keluaran model perlu dibaca bersama sumbernya.

## Rujukan teknis dan verifikasi

- [Google AI Edge · LiteRT-LM Flutter API](https://developers.google.com/edge/litert-lm/flutter)
- [Google AI Edge · Gemma 4 model dan benchmark](https://developers.google.com/edge/litert-lm/models/gemma-4)
- [Flutter Edge AI · Model installation dan streaming chat](https://pub.dev/packages/flutter_edge_ai)
- [Flutter Edge AI · LiteRT-LM engine](https://pub.dev/packages/flutter_edge_ai_litertlm)
- [Android · Storage Access Framework](https://developer.android.com/training/data-storage/shared/documents-files)

```powershell
flutter test
$model = (Resolve-Path '../0-artifacts/gemma-4-text-only.litertlm').Path
flutter test integration_test/local_ai_chat_test.dart -d windows "--dart-define=OTOCPR_SMOKE_MODEL=$model"
```
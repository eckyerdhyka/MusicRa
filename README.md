# musicRa

Pemutar musik Android bergaya Spotify dengan tema hijau. Semua lagu diambil dari YouTube Music, dan aplikasinya bisa dipakai tanpa login.

## Fitur unggulan

- **Tetap diputar saat diminimize.** Pemutaran berjalan di foreground service (`audio_service` + `just_audio`), lengkap dengan kontrol di notifikasi, layar kunci, dan tombol headset. Musik tetap jalan saat aplikasi ditutup atau di-swipe dari recent apps.
- **Tidak putus di jalan.** Begitu lagu mulai, seluruh lagu (sampai 15 menit ke depan) langsung di-buffer, jadi pindah BTS atau lewat area tanpa sinyal tidak menghentikan lagu yang sedang diputar. URL stream YouTube terikat ke IP, jadi URL yang basi setelah IP berganti otomatis diganti baru. Kalau koneksi benar-benar hilang, pemutar menunggu dan mencoba lagi sekitar dua menit sebelum berhenti, tanpa melompati lagu.
- **Download ke lokal.** Unduh satu lagu atau satu playlist sekaligus. Lagu diambil per potongan Range 2 MB agar tidak diperlambat YouTube, dan unduhan otomatis lanjut kalau URL kedaluwarsa. File dan covernya disimpan di penyimpanan aplikasi, jadi tetap bisa diputar tanpa internet.
- **Tempel link playlist.** Link playlist, album, atau mix dari YouTube dan YouTube Music (`list=PL…`, `OLAK5uy_…`, `RDCLAK…`, `browse/VL…`) langsung jadi playlist di Koleksi. Link di clipboard terdeteksi otomatis. Playlist hasil impor bisa disinkronkan ulang: lagu baru masuk di posisi yang sama seperti di YouTube (banyak playlist menaruh lagu baru di atas) dan urutannya mengikuti YouTube; lagu yang sudah tidak ada di YouTube atau ditambahkan sendiri tidak dihapus, hanya pindah ke bawah. Tombol putar besar di halaman playlist berubah jadi pause selama playlist itu yang diputar.
- **Lirik tersinkron dari banyak sumber.** Tombol Lirik di layar pemutar membuka lirik yang bergerak mengikuti lagu: baris yang dinyanyikan tertahan di sepertiga atas, baris berikutnya naik dari bawah seperti Spotify, dan mengetuk satu baris melompat ke bagian itu. Lirik dicari sekaligus di YouTube Music (versi bertimestamp untuk video yang persis diputar), [LRCLIB](https://lrclib.net), dan BetterLyrics. Video unggahan kanal lain ("Artis - Judul | Lirik", MV, remix) dicocokkan ke lagu aslinya di YouTube Music, dan nama artis dibandingkan tanpa peduli titik atau spasi (`NDX A.K.A.` = `NDXAKA`). Kalau beberapa sumber punya, sumbernya bisa dipilih. Kalau tidak ada yang punya versi tersinkron, waktu lirik biasa diperkirakan dari durasi lagu supaya tetap berjalan. Lirik yang pernah dibuka dan lirik lagu yang diunduh disimpan di perangkat, jadi tetap muncul tanpa internet.
- **Lirik dari audio.** Untuk lagu yang tidak ada liriknya di sumber mana pun, tombol "Buat lirik dari audio" mengenali nyanyian langsung dari suara lagu, sepenuhnya di HP (Whisper `base` lewat `whisper_kit`/whisper.cpp; audio diubah ke WAV 16 kHz dengan MediaCodec Android). Model ±148 MB diunduh sekali setelah konfirmasi, bisa dilanjutkan kalau putus. Hasilnya bertimestamp dan disimpan sebagai satu versi lirik lagi, tapi bisa ada kata yang salah, terutama untuk bahasa daerah; prosesnya sekitar 1–3 menit per lagu.
- **Tempel lirik sendiri.** Lirik yang disalin dari mana saja bisa ditempel di layar lirik (otomatis diambil dari clipboard; judul "Lirik" dan baris "Sumber:/Penulis lagu:" dibuang). Format LRC (`[00:12.34] …`) langsung dipakai dengan waktunya. Teks biasa bisa diberi waktu otomatis dari durasi lagu, atau disinkronkan sendiri: lagu diputar dari awal dan baris yang disorot diketuk tepat saat mulai dinyanyikan, dengan tombol Mundur kalau meleset. Hasilnya tersimpan sebagai sumber "Lirik kamu" dan selalu tampil pertama. File `.lrc`/`.txt` juga bisa dibuka langsung dari layar itu. Lirik yang salah tempel (atau hasil dari audio yang kurang pas) bisa dihapus lewat menu "Lirik dari …" → "Hapus lirik ini"; lirik dari sumber lain tetap ada, dan kalau tidak ada lagi yang tersisa, sumber-sumber dicari ulang.
- **Cadangkan & pulihkan lirik.** Menu ⋮ di Koleksi: "Cadangkan lirik" menyimpan semua lirik buatanmu (tempelan, sinkron ketuk, hasil AI) ke satu file `musicra-lirik-YYYY-MM-DD.json` di lokasi pilihanmu (Download, Drive, dll., lewat dialog file Android tanpa izin tambahan); "Pulihkan lirik" mengembalikannya, misalnya setelah install ulang atau di HP lain. Lirik tersimpan per lagu (ID video), jadi tidak hilang saat playlist dihapus, tapi ikut terhapus kalau aplikasi di-uninstall atau datanya dihapus.
- **Head unit mobil & tablet.** Setiap lagu diputar di pemutar native (ExoPlayer) yang baru: pemutar lagu sebelumnya dilepas dulu, persis seperti saat aplikasi baru dibuka. Di sebagian head unit Android hanya lagu pertama dari satu pemutar native yang terdengar; lagu berikutnya, termasuk lagu unduhan saat offline, senyap walau waktunya jalan sampai aplikasi ditutup. Audio focus juga diminta ulang setiap lagu baru dan setiap tombol putar, dan notifikasi tetap menunjukkan "sedang diputar" selama lagu berikutnya dimuat supaya service tidak dihentikan di antara lagu. Di tablet (sisi terpendek ≥ 600 dp) navigasi pindah ke rail kiri, Beranda/Cari/Koleksi memakai lebih banyak kolom, playlist dan pemutar memakai dua panel saat landscape, dan lirik lebih besar; tampilan HP tidak berubah.
- Beranda dari YouTube Music, pencarian dengan saran dan filter (Lagu, Video, Album, Playlist), radio atau autoplay saat antrean habis, antrean yang bisa diatur, acak dan ulangi, Lagu yang Disukai, serta riwayat putar.

## Cara kerja data YouTube

Lapisan `lib/youtube/` adalah porting Dart dari modul `innertube` di Convx:

| Kebutuhan | Endpoint InnerTube | Klien |
|---|---|---|
| Beranda, playlist, album | `browse` (`FEmusic_home`, `VL…`, `MPREb_…`) | `WEB_REMIX` |
| Pencarian, saran | `search`, `music/get_search_suggestions` | `WEB_REMIX` |
| Radio, autoplay, mix `RD…` | `next` | `WEB_REMIX` |
| Lirik bertimestamp | `next` → `browse` (`MPLYt_…`) | `ANDROID_MUSIC 7.21` (teks biasa: `WEB_REMIX`) |
| URL audio | `player` | `ANDROID_VR 1.43` → `VISIONOS` → `IOS` → `ANDROID_VR 1.61`, lalu `youtube_explode_dart` sebagai cadangan |

Aplikasi tidak memakai akun maupun cookie. Setiap request hanya membawa `visitorData` anonim dari `music.youtube.com/sw.js_data`. Klien stream yang terakhir berhasil akan dicoba duluan pada request berikutnya.

## Struktur

```
lib/
  youtube/   klien InnerTube, parser JSON, resolver stream, pengenal link playlist (Dart murni)
  data/      penyimpanan lokal sqflite: playlist, disukai, unduhan, riwayat
  download/  pengelola unduhan bertahap
  lyrics/    lirik: YouTube Music, LRCLIB, BetterLyrics; parser LRC/TTML; cache; lirik dari audio (Whisper)
  player/    audio handler (antrean, shuffle/repeat, autoplay, putar dari file unduhan)
  ui/        shell 3 tab, layar Beranda/Cari/Koleksi/Playlist/Player, widget bersama
tool/smoke_youtube.dart   uji langsung ke YouTube Music
```

## Menjalankan

Proyek ini memakai Flutter 3.24.5 (Dart 3.5) di `E:\Flutter\3.24.5` (lihat `.fvmrc`).

```bash
E:/Flutter/3.24.5/bin/flutter run
```

```bash
E:/Flutter/3.24.5/bin/flutter test
```

```bash
E:/Flutter/3.24.5/bin/dart run tool/smoke_youtube.dart
```

```bash
E:/Flutter/3.24.5/bin/flutter build apk --release
```

Build release masih ditandatangani dengan debug key. Siapkan keystore sendiri sebelum aplikasinya dibagikan.

### Catatan build

- Semua plugin dipaksa memakai AGP 8.5.2 milik aplikasi (lihat `android/build.gradle`), jadi hanya satu versi AGP yang perlu diunduh.
- `ndkVersion` di-set ke `27.0.12077973` karena itulah NDK yang terpasang dan memenuhi syarat plugin (26.1 ke atas). Plugin yang meminta NDK/SDK lain (`whisper_kit`: NDK 28, SDK 36) juga dipaksa memakai NDK itu dan compileSdk 35 di `android/build.gradle`.
- `minSdk` 24 (Android 7.0), syarat dari `whisper_kit`. `whisper_kit` dikunci di 0.3.0 karena 0.3.1 butuh Dart 3.9.
- Kalau koneksi sering memutus unduhan Maven ("Tag mismatch"), unduh jar yang gagal secara manual ke `~/.m2/repository`. Repo `mavenLocal()` dibaca lebih dulu, tapi hanya untuk grup Kotlin, Android tools, Flutter, `com.google.*`, dan `androidx.*`.

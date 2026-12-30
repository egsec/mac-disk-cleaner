<div align="center">

<img src="Support/Gust.png" alt="Gust simgesi" width="128">

# Gust

**Boş disk alanı menü çubuğunda, geri kazanmanın güvenli yolu da yanında.**

[English](README.md) | Türkçe

</div>

Gust, geliştiriciler için bir macOS menü çubuğu uygulaması. Ne kadar boş alan kaldığını gösterir; Xcode, npm, Docker, Ollama ve benzeri araçların bıraktığı dosyaları bulur ve işaretlediklerini siler. Arayüz sistem diline göre Türkçe veya İngilizce açılır.

## Kurulum

macOS 15 veya üzeri ve Swift 6 (Xcode 16 veya üzeri) gerekir. Hazır bir indirme henüz yok, kaynaktan kendin derlersin:

```bash
git clone https://github.com/egsec/mac-disk-cleaner.git
cd mac-disk-cleaner
./build.sh
open dist/Gust.app
```

> [!NOTE]
> `build.sh`, varsa Apple Development sertifikanla imzalar. macOS bildirim iznini imzaya bağladığı için sertifika yoksa bildirimler çalışmayabilir. Başka bir sertifika için `SIGN_IDENTITY` değişkenini ayarla.

## Neleri temizler

| Grup | Öğeler |
| --- | --- |
| Xcode | DerivedData, cihaz destek dosyaları, dokümantasyon önbelleği, önizleme verileri, Swift Package Manager, simülatörler ve runtime'ları |
| JavaScript | npm, npx, pnpm, Yarn, Bun, Deno, node-gyp |
| Python | pip, uv |
| Mobil | CocoaPods, Carthage, Gradle |
| Test tarayıcıları | Playwright, Puppeteer, Cypress |
| Editörler ve AI araçları | Kurulu Electron uygulamalarının web önbellekleri, JetBrains önbellekleri, eski Claude geçici dosyaları |
| Docker | Kullanılmayan imajlar ve build cache (Docker açıkken) |
| AI modelleri | Hugging Face, LM Studio ve Ollama modelleri, tek tek |
| AI agent worktree'leri | Claude Code, Codex ve Cursor'ın bıraktığı git worktree'leri |
| Atıl projeler | 30 gündür (değiştirilebilir) dokunulmamış projelerdeki `node_modules` gibi derleme klasörleri |
| Diğer araçlar | Homebrew, Go, Cargo, Composer, Electron |

Araçların yeniden indirdiği veya oluşturduğu önbellekler işaretli gelir. Runtime, simülatör, Docker, model, worktree ve projeleri kendin seçersin.

## Güvenlik

> [!WARNING]
> Gust dosyaları kalıcı olarak siler, Çöp Sepeti'ne göndermez. Yalnızca büyük klasörler penceresinde seçtiklerin Çöp Sepeti'ne gider.

- Onaylamadan hiçbir şey silinmez. Tek istisna haftalık temizliktir; kapalı gelir ve yalnızca işaretli önbellekleri kapsar.
- Gust bir klasörü silmeden önce yolunu `PathGuard` ile denetler. Anahtar zinciri, `.ssh`, posta, iCloud ve AI araçlarının ayarları reddedilir, sembolik bağlantılar izlenmez.
- `/private/tmp` içindeki Claude geçici klasörü dışında yalnızca ev klasöründeki dosyalar silinir. Harici disklerdeki projeler listelenir ama silinmez.
- Kullanımda olan öğe atlanır. Bu denetim silmeden hemen önce tekrarlanır.
- Commit edilmemiş değişiklik, push'lanmamış commit, yalnızca orada bulunan bir dosya, kilit, içinde çalışan bir işlem veya son 3 günde kullanım varsa worktree'ye dokunulmaz. Kalanlar `--force` olmadan `git worktree remove` ile kaldırılır.
- Projelerde yalnızca bilinen derleme klasörleri silinir. Yanında `package.json` gibi bir proje dosyası olmalı ve klasör git tarafından izlenmemelidir.
- Büyük klasörler penceresindeki klasörlerde uygulama verisi olabilir. Bu yüzden Çöp Sepeti'ne taşınırlar, alan da sepeti boşaltınca açılır. Kullanımdaki klasörler atlanır. Proje klasörlerini, başka bir aracın yönettiklerini ve Gust'ın tanıdığı kimlik bilgisi ve AI aracı klasörlerini seçemezsin. Ev klasöründeki diğer gizli klasörlerin çoğu da kapalıdır; kısa bir liste ve `.cache` içindekiler seçilebilir. Gust `Library/Application Support` içindeki her uygulamayı tanımaz, seçmeden önce klasörde ne olduğuna bak.
- Docker kendi komutlarıyla ve yerel soket üzerinden temizlenir. Volume'lara ve `Docker.raw` dosyasına dokunulmaz.

## Komut satırı

Hiçbir şey silmeden ne bulduğunu görmek için:

```bash
dist/Gust.app/Contents/MacOS/Gust --scan --projects ~/Code
```

Bildirim iznini denetleyip deneme bildirimi göndermek için:

```bash
dist/Gust.app/Contents/MacOS/Gust --test-notification
```

İzin penceresi açıkken komutu kesme; macOS bunu ret sayar.

## Geliştirme

```bash
swift build
swift test
```

Önbellek listesi [`Catalog.swift`](Sources/Gust/Core/Catalog.swift) dosyasında.

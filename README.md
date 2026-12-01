# DanieWatch

Native Android streaming-catalog application built with **Flutter**, **Riverpod 2**, **GoRouter**, **Supabase**, **SQLite (`sqflite`)**, **Media3 (`better_player_plus`)**, and **`native_muxer`**.

## Architecture

- **`lib/core/`** — Environment configuration (`Env`), routing (`AppRouter`), theme (`AppTheme`), deep links (`DeepLinkService`), notifications (`NotificationService`), and OTA self-updater (`AppUpdateService`).
- **`lib/data/`** — Local SQLite database (`AppDatabase`), TMDB/OMDb HTTP clients, content/posting repositories, and download manager (`DownloadManager`).
- **`lib/domain/`** — Immutable domain models (`ManifestItem`, `ContentDetail`, `SupportTicket`, `AppUpdateInfo`, `PostingRecord`, etc.).
- **`lib/services/`** — Stream extraction (`SitePostExtractor`, `VcloudExtractorService`, `ProviderRegistry`, `MovieSiteScraperService`), HLS playlist parsing (`M3u8Parser`), and foreground download isolate (`BackgroundDownloadService` + `HlsDownloaderService`).
- **`lib/presentation/`** — Riverpod providers, screens (Home, Explore/Search, Details, Watchlist, Downloads, Video Player, Profile, Requests, Admin Console), and reusable UI components.
- **`packages/better_player_plus/`** — Local Media3/ExoPlayer video player package.
- **`packages/native_muxer/`** — Zero-overhead Android `MediaExtractor`/`MediaMuxer` + Media3 `Transformer` `.ts` → `.mp4` muxer.
- **`vercel-app/`** & **`docs/`** — Deep-link web landing site & architecture documentation.
- **`cloudflare_worker/`** — Optional edge-caching catalog scraper worker.

## Local Setup & Running

1. Create `.dart_define.env` in the repository root with:
   ```env
   SUPABASE_URL=https://<project>.supabase.co
   SUPABASE_ANON_KEY=<anon-key>
   GITHUB_RAW_BASE_URL=https://raw.githubusercontent.com/<owner>/<db-repo>/main
   TMDB_API_KEY=<tmdb-key>
   OMDB_API_KEY=<omdb-key>
   GOOGLE_WEB_CLIENT_ID=<client-id>.apps.googleusercontent.com
   APP_VERSION=1.3.5
   ```
2. Fetch packages:
   ```bash
   flutter pub get
   ```
3. Run static analysis & tests:
   ```bash
   flutter analyze
   flutter test
   ```
4. Run or build APK (split per ABI recommended):
   ```bash
   flutter run --dart-define-from-file=.dart_define.env
   flutter build apk --release --split-per-abi --dart-define-from-file=.dart_define.env
   ```

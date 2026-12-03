-- Push v1.3.6 force update and latest verified provider domains to public.app_config
-- Target project: jeotfdtmfdyywktktikz

INSERT INTO public.app_config (key, value, updated_at)
VALUES (
  'app_update',
  $${
    "version": "1.3.6",
    "title": "Update Available! (v1.3.6)",
    "description": "• Redesigned Support Chat with faster replies\n• Fixed video resume and smoother animations\n• Fixed installation across Android 9–16 devices",
    "file_size_mb": 78.2,
    "download_url": "https://github.com/aadil12347/DanieWatch_Antigratiy_APK/releases/download/v1.3.6/app-release.apk",
    "download_urls": {
      "universal": "https://github.com/aadil12347/DanieWatch_Antigratiy_APK/releases/download/v1.3.6/app-release.apk",
      "arm64-v8a": "https://github.com/aadil12347/DanieWatch_Antigratiy_APK/releases/download/v1.3.6/app-release.apk",
      "armeabi-v7a": "https://github.com/aadil12347/DanieWatch_Antigratiy_APK/releases/download/v1.3.6/app-release.apk",
      "x86_64": "https://github.com/aadil12347/DanieWatch_Antigratiy_APK/releases/download/v1.3.6/app-release.apk"
    }
  }$$::jsonb,
  NOW()
)
ON CONFLICT (key) DO UPDATE
SET value = EXCLUDED.value,
    updated_at = NOW();

INSERT INTO public.app_config (key, value, updated_at)
VALUES (
  'provider_domains',
  $${
    "vegamovies": "https://vegamovies.latino",
    "rogmovies": "https://rogmovies.beauty",
    "vcloud": "https://vcloud.my",
    "hubcloud": "https://hubcloud.mov",
    "gdflix": "https://new10.gdflix.io"
  }$$::jsonb,
  NOW()
)
ON CONFLICT (key) DO UPDATE
SET value = EXCLUDED.value,
    updated_at = NOW();

SELECT key, value, updated_at
FROM public.app_config
WHERE key IN ('app_update', 'provider_domains');

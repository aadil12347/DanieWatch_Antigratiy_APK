/**
 * DanieWatch Cloudflare Worker Edge Scraper & Cache
 *
 * Provides fast (<80ms) cached JSON responses for:
 * - /api/home (Top 10 Indian Today 2026, Top 10 Hindi Dub Today, Featured Carousel)
 * - /api/category?name=korean&page=1
 */

const VEGA_BASE = 'https://vegamovies.gallery';
const ROG_BASE = 'https://rogmovies.best';

const EXCLUDED_PATTERNS = /roadies|bigg?\s*boss|dance\s*master|hustle|top\s*1\s*%|top\s*1\s*percent|sa\s*re\s*ga\s*ma|sare\s*gama|best\s*dancer|beat\s*dancer|khatron\s*ke\s*khiladi|got\s*latent|kapil\s*show|reality|tv-show|rise\s*and\s*fall|family\s*full\s*house|indian\s*idol|splitsvilla|super\s*singer|masterchef|voice\s*of\s*india|jhalak\s*dikhhla\s*jaa|nach\s*baliye|comedy\s*circus|laughter\s*challenge|fear\s*factor|lock\s*upp|temptation\s*island|talent\s*hunt|competition/i;

function cleanTitle(raw) {
  if (!raw) return '';
  return raw
    .replace(/&#038;|&amp;/gi, '&')
    .replace(/&#8211;/gi, '-')
    .replace(/&#8217;/gi, "'")
    .replace(/&quot;/gi, '"')
    .replace(/<[^>]+>/g, '')
    .replace(/\s+/g, ' ')
    .trim();
}

function cleanDisplayTitle(raw) {
  let t = cleanTitle(raw);
  if (t.toLowerCase().startsWith('download ')) {
    t = t.substring(9).trim();
  }
  t = t.replace(/\s*[\{\[].*?[\}\]]/g, ' ');
  t = t.replace(/\s*(?:Full Movie|Complete Web Series|WEB-DL|HDTC|PreDVD|HDRip|x264|HEVC|H\.264|HQ|UnCut|ORG\.?|LiNE|Hindi|Dual Audio|Tamil|Telugu|Punjabi|JioHotstar|SonyLiv|Netflix|AMZN|Zee5|–|\*No Ads\*|480p|720p|1080p|2160p).*$/i, '');
  t = t.replace(/\s+/g, ' ').trim();
  return t.length >= 3 ? t : cleanTitle(raw);
}

function syntheticIdFromKey(key) {
  let fnv = 0x811c9dc5;
  for (let i = 0; i < key.length; i++) {
    fnv ^= key.charCodeAt(i);
    fnv = Math.imul(fnv, 0x01000193) >>> 0;
  }
  return 100000000 + (fnv % 1900000000);
}

function parseCards(html, site) {
  const cards = [];
  const seenUrls = new Set();
  const cleanHtml = (html || '').replace(/<script[\s\S]*?<\/script>/gi, '').replace(/<style[\s\S]*?<\/style>/gi, '');
  const cardRegex = /<div class="poster-card"[^>]*>([\s\S]*?)(?=<div class="poster-card"|<\/section>|<\/main>|<nav class="pagination"|$)/gi;
  const urlRegex = /<meta itemprop="url" content="([^"]+)"|<a\s+[^>]*href="([^"]+)"/i;
  const imgRegex = /<img[^>]+(?:src|data-src)="([^"]+)"/i;
  const altRegex = /alt="([^"]+)"/i;
  const titleRegex = /class="poster-title"[^>]*>([\s\S]*?)<\/(?:p|div|h\d)>/i;
  const rateRegex = /itemprop="ratingValue" content="([^"]+)"|imdb-score[^>]*>[^\d]*(\d+(?:\.\d+)?)/i;

  let match;
  while ((match = cardRegex.exec(cleanHtml)) !== null) {
    const block = match[1] || '';
    const urlM = block.match(urlRegex);
    const postUrl = urlM ? (urlM[1] || urlM[2]) : null;
    if (!postUrl || postUrl.startsWith('javascript:') || postUrl.includes('${') || seenUrls.has(postUrl)) continue;

    const imgM = block.match(imgRegex);
    const altM = block.match(altRegex);
    const titleM = block.match(titleRegex);
    const rateM = block.match(rateRegex);

    const rawTitle = (titleM && titleM[1] ? titleM[1].replace(/<[^>]+>/g, '').trim() : '') || (altM && altM[1]) || '';
    const title = cleanDisplayTitle(rawTitle);
    if (title.length <= 2 || title.includes('${')) continue;

    const rawPoster = (imgM && imgM[1]) || '';
    const poster = (rawPoster.includes('${') || rawPoster.startsWith('javascript:')) ? '' : rawPoster;
    const rateRaw = rateM ? parseFloat(rateM[1] || rateM[2]) : NaN;
    const rating = (!Number.isNaN(rateRaw) && rateRaw >= 0 && rateRaw <= 10) ? rateRaw : 0.0;

    seenUrls.add(postUrl);
    const isTv = /season|\bs\d+\b|series|k-drama|episode|tv-show/i.test(rawTitle) ||
      postUrl.includes('series') || postUrl.includes('season');
    const yearMatch = rawTitle.match(/\((\d{4})\)/);
    const year = yearMatch ? parseInt(yearMatch[1], 10) : (postUrl.includes('2026') ? 2026 : new Date().getFullYear());
    const id = syntheticIdFromKey(postUrl);

    // Emit both snake_case (ManifestItem.fromJson) and camelCase (ScrapedSiteCard) fields
    cards.push({
      id,
      media_type: isTv ? 'tv' : 'movie',
      title,
      raw_title: cleanTitle(rawTitle),
      poster_url: poster,
      post_url: postUrl,
      release_year: year,
      vote_average: rating,
      postUrl,
      posterUrl: poster,
      rating,
      site,
    });
  }

  return cards;
}

async function fetchWithTimeout(url, timeoutMs = 8000) {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), timeoutMs);
  try {
    const res = await fetch(url, {
      signal: controller.signal,
      headers: {
        'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36',
        'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
      },
    });
    if (res.ok) {
      return await res.text();
    }
  } catch (err) {
    console.error(`Fetch failed for ${url}:`, err);
  } finally {
    clearTimeout(timer);
  }
  return '';
}

export default {
  async fetch(request, env, ctx) {
    const url = new URL(request.url);

    if (request.method === 'OPTIONS') {
      return new Response(null, {
        headers: {
          'Access-Control-Allow-Origin': '*',
          'Access-Control-Allow-Methods': 'GET, OPTIONS',
          'Access-Control-Allow-Headers': 'Content-Type',
        },
      });
    }

    const cacheKey = new Request(url.toString(), request);
    const cache = caches.default;
    let response = await cache.match(cacheKey);

    if (response) {
      const newHeaders = new Headers(response.headers);
      newHeaders.set('X-Cache', 'HIT');
      newHeaders.set('Access-Control-Allow-Origin', '*');
      return new Response(response.body, {
        status: response.status,
        headers: newHeaders,
      });
    }

    if (url.pathname === '/api/home') {
      const [rog2026p1, rog2026p2, vegaHome, rogHome] = await Promise.all([
        fetchWithTimeout(`${ROG_BASE}/movies-by-year/2026/`),
        fetchWithTimeout(`${ROG_BASE}/movies-by-year/2026/page/2/`),
        fetchWithTimeout(VEGA_BASE),
        fetchWithTimeout(ROG_BASE),
      ]);

      const rog2026Cards1 = parseCards(rog2026p1, 'rogmovies');
      const rog2026Cards2 = parseCards(rog2026p2, 'rogmovies');
      const vegaCards = parseCards(vegaHome, 'vegamovies');
      const rogCards = parseCards(rogHome, 'rogmovies');

      const usedUrls = new Set();
      const usedKeys = new Set();
      function cleanKey(t) {
        return (t || '').toLowerCase().replace(/[^a-z0-9]/g, '');
      }

      function markUsed(card) {
        usedUrls.add(card.post_url);
        const k = cleanKey(card.title);
        if (k.length > 5) usedKeys.add(k);
      }

      function isUsed(card) {
        if (usedUrls.has(card.post_url)) return true;
        const k = cleanKey(card.title);
        if (k.length > 5) {
          for (const u of usedKeys) {
            if (k.includes(u) || u.includes(k)) return true;
          }
        }
        return false;
      }

      const top10Indian = [];
      for (const card of [...rog2026Cards1, ...rog2026Cards2]) {
        if (EXCLUDED_PATTERNS.test(card.raw_title)) continue;
        if (!isUsed(card)) {
          card.is_trending = true;
          card.trending_rank = top10Indian.length + 1;
          top10Indian.push(card);
          markUsed(card);
          if (top10Indian.length >= 10) break;
        }
      }

      const carousel = vegaCards
        .filter(c => !EXCLUDED_PATTERNS.test(c.raw_title))
        .slice(0, 5)
        .map((c, i) => ({
          ...c,
          is_trending: true,
          trending_rank: i + 1,
        }));

      const top10HindiDub = [];
      let rIdx = 0;
      let vIdx = 0;

      for (let i = 0; i < 5; i++) {
        while (rIdx < rogCards.length && (isUsed(rogCards[rIdx]) || EXCLUDED_PATTERNS.test(rogCards[rIdx].raw_title))) rIdx++;
        if (rIdx < rogCards.length) {
          const card = { ...rogCards[rIdx++], is_trending: true };
          markUsed(card);
          top10HindiDub.push(card);
        }

        while (vIdx < vegaCards.length && (isUsed(vegaCards[vIdx]) || EXCLUDED_PATTERNS.test(vegaCards[vIdx].raw_title))) vIdx++;
        if (vIdx < vegaCards.length) {
          const card = { ...vegaCards[vIdx++], is_trending: true };
          markUsed(card);
          top10HindiDub.push(card);
        }
      }

      while (top10HindiDub.length < 10 && rIdx < rogCards.length) {
        if (!isUsed(rogCards[rIdx]) && !EXCLUDED_PATTERNS.test(rogCards[rIdx].raw_title)) {
          const card = { ...rogCards[rIdx], is_trending: true };
          markUsed(card);
          top10HindiDub.push(card);
        }
        rIdx++;
      }
      while (top10HindiDub.length < 10 && vIdx < vegaCards.length) {
        if (!isUsed(vegaCards[vIdx]) && !EXCLUDED_PATTERNS.test(vegaCards[vIdx].raw_title)) {
          const card = { ...vegaCards[vIdx], is_trending: true };
          markUsed(card);
          top10HindiDub.push(card);
        }
        vIdx++;
      }

      top10HindiDub.forEach((item, index) => {
        item.trending_rank = index + 1;
      });

      const hasData = top10Indian.length > 0 || top10HindiDub.length > 0 || carousel.length > 0;
      const payload = {
        carousel,
        top10Indian,
        top10HindiDub,
        cached_at: new Date().toISOString(),
      };

      response = new Response(JSON.stringify(payload), {
        status: hasData ? 200 : 502,
        headers: {
          'Content-Type': 'application/json',
          'Cache-Control': hasData ? 'public, max-age=300, s-maxage=600' : 'no-store',
          'Access-Control-Allow-Origin': '*',
          'X-Cache': 'MISS',
        },
      });

      if (hasData) {
        ctx.waitUntil(cache.put(cacheKey, response.clone()));
      }
      return response;
    }

    if (url.pathname === '/api/category') {
      const name = (url.searchParams.get('name') || '').toLowerCase().trim();
      if (!/^[a-z0-9-]+$/.test(name)) {
        return new Response(JSON.stringify({ error: 'Invalid category slug' }), {
          status: 400,
          headers: { 'Content-Type': 'application/json', 'Access-Control-Allow-Origin': '*' },
        });
      }
      const rawPage = parseInt(url.searchParams.get('page') || '1', 10);
      const page = Number.isFinite(rawPage) && rawPage >= 1 ? rawPage : 1;

      let targetUrl = '';
      let site = 'vegamovies';

      if (name === 'korean') {
        targetUrl = page === 1 ? `${VEGA_BASE}/korean-series/` : `${VEGA_BASE}/korean-series/page/${page}/`;
      } else if (name === 'chinese') {
        targetUrl = page === 1 ? `${VEGA_BASE}/chinese-series/` : `${VEGA_BASE}/chinese-series/page/${page}/`;
      } else if (name === 'anime') {
        targetUrl = page === 1 ? `${VEGA_BASE}/anime-series/` : `${VEGA_BASE}/anime-series/page/${page}/`;
      } else if (name === 'indian' || name === 'bollywood') {
        site = 'rogmovies';
        targetUrl = page === 1 ? `${ROG_BASE}/` : `${ROG_BASE}/page/${page}/`;
      } else {
        targetUrl = page === 1 ? `${VEGA_BASE}/movies-by-genres/${name}/` : `${VEGA_BASE}/movies-by-genres/${name}/page/${page}/`;
      }

      const html = await fetchWithTimeout(targetUrl);
      const items = parseCards(html, site).filter(c => !EXCLUDED_PATTERNS.test(c.raw_title));

      const payload = {
        category: name,
        page,
        items,
        cached_at: new Date().toISOString(),
      };

      response = new Response(JSON.stringify(payload), {
        status: items.length > 0 ? 200 : 502,
        headers: {
          'Content-Type': 'application/json',
          'Cache-Control': items.length > 0 ? 'public, max-age=600, s-maxage=900' : 'no-store',
          'Access-Control-Allow-Origin': '*',
          'X-Cache': 'MISS',
        },
      });

      if (items.length > 0) {
        ctx.waitUntil(cache.put(cacheKey, response.clone()));
      }
      return response;
    }

    return new Response(JSON.stringify({ error: 'Endpoint not found' }), {
      status: 404,
      headers: { 'Content-Type': 'application/json', 'Access-Control-Allow-Origin': '*' },
    });
  },
};

// "Find nearby doctors" — two steps chained together:
//
//   1. AI (Gemini, same client as ai.js) reads the patient's described
//      medical condition/symptom and maps it to ONE specialist type from
//      a fixed list (e.g. "Cardiologist"). This is deliberately just a
//      *category* lookup, not a diagnosis — the same "never diagnose"
//      boundary the chatbot follows in server.js applies here too. The
//      patient can also skip this entirely and pass `specialty` directly
//      (used when they tap one of the quick-pick chips in the app
//      instead of typing a symptom).
//
//   2. SerpApi's Google Maps engine (engine=google_maps) looks up real
//      doctors/clinics of that specialty near the patient's coordinates.
//      This replaces the old Google Places API integration. SerpApi
//      returns what the public Google Maps page shows (rating, review
//      count, address, phone, website, opening state, weekly hours,
//      thumbnail), so one search call already includes the phone number
//      — the old per-doctor "Place Details" enrichment calls are gone,
//      which makes a search far cheaper in API quota.
//
// What's new compared to the Places version:
//   - Real distance (haversine) from the patient to every result, with a
//     hard radius cut-off (Maps itself only *biases* towards the area).
//   - Sort modes: best match (default), nearest, highest rated, most
//     reviewed. "Best match" blends a review-count-weighted rating with
//     distance, so a 5.0 from 6 reviews doesn't beat a 4.8 from 900.
//   - Filters: open now, minimum rating (can only be stricter than the
//     server floor), "has a phone number".
//   - Paging ("load more") using SerpApi's `start` offset.
//   - An in-memory result cache (SERPAPI_CACHE_MINUTES), so repeating or
//     re-sorting the same search doesn't burn another SerpApi search.
//   - POST /details: full weekly hours, website, description and a few
//     top reviews for one doctor, fetched only when the patient taps it.
//
// Requires SERPAPI_API_KEY in .env (see .env.example). Nothing here is
// persisted to the database — this is a stateless proxy + filter, same
// spirit as parse-prescription/summarize-report in server.js.

const express = require('express');
const { requireAuth } = require('./auth');
const { generateWithRetry, isOverloadedError, isQuotaExceededError, PRIMARY_MODEL } = require('./ai');

const router = express.Router();
router.use(requireAuth);

const SERPAPI_URL = 'https://serpapi.com/search.json';
const SERPAPI_TIMEOUT_MS = 25000;
const SERPAPI_PAGE_SIZE = 20; // Google Maps pages via SerpApi are 20 apart
const MAX_PAGE = 3; // pages 0..3 => at most 4 SerpApi searches per query

// Keeping this to a fixed, known-good list (rather than letting the model
// invent free-text specialties) means step 2's Maps search is always
// searching for a real, recognizable specialty term.
const SPECIALIST_TYPES = [
  'General Physician',
  'Cardiologist',
  'Dermatologist',
  'Pediatrician',
  'Gynecologist',
  'Orthopedist',
  'ENT Specialist',
  'Neurologist',
  'Psychiatrist',
  'Dentist',
  'Ophthalmologist',
  'Pulmonologist',
  'Gastroenterologist',
  'Endocrinologist',
  'Urologist',
  'Nephrologist',
  'Oncologist',
  'Rheumatologist',
];

const SPECIALIST_PROMPT = `You help a patient figure out what KIND of\ndoctor to look for based on a symptom or medical condition they describe.\nYou are NOT diagnosing them and must never name a disease or condition in\nyour reasoning — you are only picking the right category of specialist to\nsearch for nearby, the same way a receptionist would when booking someone\nin. Choose exactly one option from this fixed list (copy it exactly,\ncharacter for character):\n${SPECIALIST_TYPES.map((s) => `- ${s}`).join('\n')}\nIf the description is general, vague, mentions multiple unrelated things,\nor you are not confident, choose \"General Physician\" — that is always a\nsafe default a patient can start with. Return ONLY valid JSON, no prose,\nno markdown fences, in this exact shape:\n{"specialist":"","reason":""}\n"reason" is one short, plain-language sentence explaining the pick to the\npatient (e.g. "Skin-related concerns are usually a good fit for a\ndermatologist.") — never mention a specific disease name in it.`;

async function pickSpecialist(medicalCondition) {
  const response = await generateWithRetry({
    model: PRIMARY_MODEL,
    contents: `Patient's description: ${medicalCondition}`,
    config: {
      systemInstruction: SPECIALIST_PROMPT,
      responseMimeType: 'application/json',
    },
  });
  const parsed = JSON.parse(response.text);
  const specialist = SPECIALIST_TYPES.includes(parsed.specialist)
    ? parsed.specialist
    : 'General Physician';
  return { specialist, reason: parsed.reason || '' };
}

// Minimum bar for what counts as "good reviews" / "qualified, experienced"
// — tunable via env without a code change. A patient can raise the rating
// bar in the app, but never lower it below this floor.
const MIN_RATING = parseFloat(process.env.DOCTOR_MIN_RATING || '4.0');
const MIN_REVIEWS = parseInt(process.env.DOCTOR_MIN_REVIEWS || '5', 10);
const MAX_RESULTS = 25;
const CACHE_MINUTES = parseFloat(process.env.SERPAPI_CACHE_MINUTES || '360');

// ---------------------------------------------------------------------
// Small helpers
// ---------------------------------------------------------------------

class SerpApiError extends Error {
  constructor(code, message, status) {
    super(message);
    this.code = code;
    this.status = status;
  }
}

function haversineKm(lat1, lon1, lat2, lon2) {
  const R = 6371;
  const toRad = (d) => (d * Math.PI) / 180;
  const dLat = toRad(lat2 - lat1);
  const dLon = toRad(lon2 - lon1);
  const a =
    Math.sin(dLat / 2) ** 2 +
    Math.cos(toRad(lat1)) * Math.cos(toRad(lat2)) * Math.sin(dLon / 2) ** 2;
  return 2 * R * Math.asin(Math.sqrt(a));
}

// SerpApi's `ll` wants "@lat,lng,<zoom>z". Convert the patient's search
// radius into the zoom level whose ~800px-wide viewport covers it:
//   metersPerPixel = 156543.03 * cos(lat) / 2^zoom
function zoomForRadius(latitude, radiusMeters) {
  const cos = Math.max(Math.cos((latitude * Math.PI) / 180), 0.05);
  const zoom = Math.log2((156543.03 * cos * 800) / (2 * radiusMeters));
  return Math.min(Math.max(Math.round(zoom), 3), 21);
}

// Deep links using Google's documented Maps URL scheme, so they open in
// the phone's Maps app (or the browser) without any API key.
function mapsUrlFor(lat, lng, placeId, name) {
  if (typeof lat === 'number' && typeof lng === 'number') {
    const u = new URL('https://www.google.com/maps/search/');
    u.searchParams.set('api', '1');
    u.searchParams.set('query', `${lat},${lng}`);
    if (placeId) u.searchParams.set('query_place_id', placeId);
    return u.toString();
  }
  const u = new URL('https://www.google.com/maps/search/');
  u.searchParams.set('api', '1');
  u.searchParams.set('query', name || '');
  return u.toString();
}

function directionsUrlFor(lat, lng, placeId) {
  if (typeof lat !== 'number' || typeof lng !== 'number') return null;
  const u = new URL('https://www.google.com/maps/dir/');
  u.searchParams.set('api', '1');
  u.searchParams.set('destination', `${lat},${lng}`);
  if (placeId) u.searchParams.set('destination_place_id', placeId);
  return u.toString();
}

// SerpApi gives the live status as free text, e.g. "Open ⋅ Closes 8 pm",
// "Closed ⋅ Opens 9 am", "Closes soon ⋅ 6 pm", "Open 24 hours",
// "Temporarily closed", "Permanently closed". Turn it into a tri-state.
function parseOpenState(openState) {
  if (!openState || typeof openState !== 'string') {
    return { isOpenNow: null, permanentlyClosed: false };
  }
  const s = openState.trim().toLowerCase();
  if (s.includes('permanently closed')) return { isOpenNow: false, permanentlyClosed: true };
  if (s.startsWith('closed') || s.includes('temporarily closed') || s.startsWith('opens')) {
    return { isOpenNow: false, permanentlyClosed: false };
  }
  if (s.startsWith('open') || s.startsWith('closes')) {
    return { isOpenNow: true, permanentlyClosed: false };
  }
  return { isOpenNow: null, permanentlyClosed: false };
}

const DAYS = ['sunday', 'monday', 'tuesday', 'wednesday', 'thursday', 'friday', 'saturday'];

// SerpApi returns hours either as an object {monday: "9 am–5 pm", ...}
// (operating_hours) or as an array of single-key objects (hours). Normalise
// both to an ordered list [{day, hours}] starting Monday.
function normaliseHours(raw) {
  if (!raw) return [];
  const map = {};
  if (Array.isArray(raw)) {
    for (const item of raw) {
      if (item && typeof item === 'object') {
        for (const [k, v] of Object.entries(item)) map[String(k).toLowerCase()] = String(v);
      }
    }
  } else if (typeof raw === 'object') {
    for (const [k, v] of Object.entries(raw)) map[String(k).toLowerCase()] = String(v);
  }
  const order = ['monday', 'tuesday', 'wednesday', 'thursday', 'friday', 'saturday', 'sunday'];
  return order.filter((d) => map[d]).map((d) => ({ day: d, hours: map[d] }));
}

function hoursTodayFrom(hoursList) {
  const today = DAYS[new Date().getDay()];
  const entry = hoursList.find((h) => h.day === today);
  return entry ? entry.hours : null;
}

// Rating weighted by how many reviews back it up (a Bayesian average
// pulled toward a prior of 4.0 with the weight of 20 reviews), so tiny
// sample sizes can't outrank well-established doctors.
function weightedRating(rating, reviews) {
  const prior = 4.0;
  const weight = 20;
  return (rating * reviews + prior * weight) / (reviews + weight);
}

// Higher = better. Rating quality dominates; distance is a gentle
// tie-breaker that fades to nothing at the edge of the search radius.
function matchScore(d, radiusKm) {
  const quality = weightedRating(d.rating, d.reviewCount); // ~3.5–5
  const nearness = d.distanceKm == null ? 0.5 : Math.max(0, 1 - d.distanceKm / radiusKm);
  const openBonus = d.isOpenNow === true ? 0.15 : 0;
  return quality + nearness * 0.6 + openBonus;
}

// ---------------------------------------------------------------------
// SerpApi + cache
// ---------------------------------------------------------------------

const cache = new Map(); // key -> { expires, value }
const CACHE_MAX_ENTRIES = 300;

function cacheGet(key) {
  const hit = cache.get(key);
  if (!hit) return null;
  if (hit.expires < Date.now()) {
    cache.delete(key);
    return null;
  }
  return hit.value;
}

function cacheSet(key, value) {
  if (CACHE_MINUTES <= 0) return;
  if (cache.size >= CACHE_MAX_ENTRIES) {
    // Map iterates in insertion order, so the first key is the oldest.
    cache.delete(cache.keys().next().value);
  }
  cache.set(key, { expires: Date.now() + CACHE_MINUTES * 60 * 1000, value });
}

async function serpApiGet(params) {
  const apiKey = process.env.SERPAPI_API_KEY;
  if (!apiKey) {
    throw new SerpApiError(
      'maps_not_configured',
      "Doctor search isn't set up on the server yet (missing SERPAPI_API_KEY).",
      500
    );
  }

  const url = new URL(SERPAPI_URL);
  for (const [k, v] of Object.entries(params)) {
    if (v !== undefined && v !== null) url.searchParams.set(k, String(v));
  }
  url.searchParams.set('api_key', apiKey);

  let res;
  try {
    res = await fetch(url, { signal: AbortSignal.timeout(SERPAPI_TIMEOUT_MS) });
  } catch (err) {
    console.error('SerpApi request failed:', err.message);
    throw new SerpApiError(
      'places_lookup_failed',
      'Could not reach the map search service right now. Please try again shortly.',
      502
    );
  }

  let data = null;
  try {
    data = await res.json();
  } catch (_) {
    // fall through to the status handling below
  }

  if (res.status === 401 || res.status === 403) {
    console.error('SerpApi rejected the API key (HTTP', res.status, ')');
    throw new SerpApiError(
      'maps_not_configured',
      'Doctor search is not set up correctly on the server (invalid SERPAPI_API_KEY).',
      500
    );
  }
  if (res.status === 429) {
    throw new SerpApiError(
      'maps_quota_exceeded',
      'The map search service has hit its usage limit for now. Please try again later.',
      429
    );
  }

  const errText = data && typeof data.error === 'string' ? data.error : null;
  if (errText) {
    // "Google Maps hasn't returned any results for this query." is just an
    // empty result set, not a failure.
    if (/hasn'?t returned any results|no results/i.test(errText)) return { local_results: [] };
    if (/run out of searches|plan.*limit|exceeded/i.test(errText)) {
      throw new SerpApiError(
        'maps_quota_exceeded',
        'The map search service has hit its usage limit for now. Please try again later.',
        429
      );
    }
    if (/invalid api key/i.test(errText)) {
      throw new SerpApiError(
        'maps_not_configured',
        'Doctor search is not set up correctly on the server (invalid SERPAPI_API_KEY).',
        500
      );
    }
    console.error('SerpApi error:', errText);
    throw new SerpApiError(
      'places_lookup_failed',
      'Could not look up nearby doctors right now. Please try again shortly.',
      502
    );
  }

  if (!res.ok || !data) {
    console.error('SerpApi unexpected response, HTTP', res.status);
    throw new SerpApiError(
      'places_lookup_failed',
      'Could not look up nearby doctors right now. Please try again shortly.',
      502
    );
  }
  return data;
}

// One SerpApi search for a (location, specialist, radius, page), cached.
async function searchMaps({ latitude, longitude, specialist, radius, page }) {
  const key = [
    latitude.toFixed(3), // ~110 m — the same spot re-tapped hits the cache
    longitude.toFixed(3),
    specialist,
    radius,
    page,
  ].join('|');
  const cached = cacheGet(key);
  if (cached) return { results: cached, fromCache: true };

  const zoom = zoomForRadius(latitude, radius);
  const data = await serpApiGet({
    engine: 'google_maps',
    type: 'search',
    q: specialist,
    ll: `@${latitude},${longitude},${zoom}z`,
    hl: 'en',
    start: page * SERPAPI_PAGE_SIZE,
  });

  const results = Array.isArray(data.local_results) ? data.local_results : [];
  cacheSet(key, results);
  return { results, fromCache: false };
}

// Shape one SerpApi local_result into what the app consumes. Field names
// the app already relied on (placeId, name, specialty, rating,
// reviewCount, address, isOpenNow, latitude, longitude, phone, mapsUrl)
// are unchanged; everything else is additive.
function shapeDoctor(p, specialist, origin) {
  const lat = p.gps_coordinates?.latitude ?? null;
  const lng = p.gps_coordinates?.longitude ?? null;
  const placeId = p.place_id || p.data_id || '';
  const { isOpenNow, permanentlyClosed } = parseOpenState(p.open_state);
  const hours = normaliseHours(p.operating_hours || p.hours);
  const distanceKm =
    lat != null && lng != null ? haversineKm(origin.latitude, origin.longitude, lat, lng) : null;

  return {
    placeId,
    dataId: p.data_id || null,
    name: p.title || 'Unknown',
    specialty: specialist,
    placeType: p.type || (Array.isArray(p.types) ? p.types[0] : '') || '',
    rating: typeof p.rating === 'number' ? p.rating : null,
    reviewCount: typeof p.reviews === 'number' ? p.reviews : null,
    address: p.address || '',
    isOpenNow,
    openState: p.open_state || null,
    hoursToday: hoursTodayFrom(hours),
    latitude: lat,
    longitude: lng,
    distanceKm: distanceKm == null ? null : Math.round(distanceKm * 10) / 10,
    phone: p.phone || null,
    website: p.website || null,
    thumbnail: p.thumbnail || null,
    description: p.description || null,
    mapsUrl: mapsUrlFor(lat, lng, placeId, p.title),
    directionsUrl: directionsUrlFor(lat, lng, placeId),
    _permanentlyClosed: permanentlyClosed,
  };
}

// ---------------------------------------------------------------------
// POST /api/doctors/nearby
// ---------------------------------------------------------------------

const SORT_MODES = ['best', 'distance', 'rating', 'reviews'];

router.post('/nearby', async (req, res) => {
  try {
    const {
      latitude,
      longitude,
      medicalCondition,
      specialty,
      radiusMeters,
      sortBy,
      openNow,
      minRating,
      hasPhone,
      page,
    } = req.body;

    if (typeof latitude !== 'number' || typeof longitude !== 'number') {
      return res.status(400).json({ error: 'missing_location' });
    }
    if (!process.env.SERPAPI_API_KEY) {
      return res.status(500).json({
        error: 'maps_not_configured',
        message: "Doctor search isn't set up on the server yet (missing SERPAPI_API_KEY).",
      });
    }

    // Step 1: work out which kind of doctor to look for.
    let specialist, specialistReason;
    if (specialty && SPECIALIST_TYPES.includes(specialty)) {
      // Patient picked a specialty chip directly in the app — skip the AI
      // call entirely, both to save quota and because there's nothing to
      // infer.
      specialist = specialty;
      specialistReason = '';
    } else if (medicalCondition && medicalCondition.trim()) {
      ({ specialist, reason: specialistReason } = await pickSpecialist(medicalCondition.trim()));
    } else {
      specialist = 'General Physician';
      specialistReason = '';
    }

    // Step 2: real, nearby, rated doctors of that specialty.
    const radius = Math.min(Math.max(radiusMeters || 5000, 500), 50000);
    const radiusKm = radius / 1000;
    const pageNum = Math.min(Math.max(parseInt(page || 0, 10) || 0, 0), MAX_PAGE);
    const sort = SORT_MODES.includes(sortBy) ? sortBy : 'best';
    // The patient may be stricter than the server floor, never looser.
    const ratingBar = Math.min(
      Math.max(typeof minRating === 'number' ? minRating : 0, MIN_RATING),
      5
    );

    const origin = { latitude, longitude };
    const { results: raw, fromCache } = await searchMaps({
      latitude,
      longitude,
      specialist,
      radius,
      page: pageNum,
    });

    // Only "good review / qualified / experienced" doctors — never an
    // unfiltered list. Also drops anything Google marks permanently
    // closed, and anything outside the requested radius.
    let doctors = raw
      .map((p) => shapeDoctor(p, specialist, origin))
      .filter((d) => !d._permanentlyClosed)
      .filter((d) => d.rating != null && d.rating >= ratingBar)
      .filter((d) => d.reviewCount != null && d.reviewCount >= MIN_REVIEWS)
      .filter((d) => d.distanceKm == null || d.distanceKm <= radiusKm);

    if (openNow === true) doctors = doctors.filter((d) => d.isOpenNow === true);
    if (hasPhone === true) doctors = doctors.filter((d) => d.phone);

    for (const d of doctors) d._score = matchScore(d, radiusKm);
    const comparators = {
      best: (a, b) => b._score - a._score,
      distance: (a, b) => (a.distanceKm ?? 1e9) - (b.distanceKm ?? 1e9),
      rating: (a, b) => b.rating - a.rating || b.reviewCount - a.reviewCount,
      reviews: (a, b) => b.reviewCount - a.reviewCount || b.rating - a.rating,
    };
    doctors.sort(comparators[sort]);
    doctors = doctors.slice(0, MAX_RESULTS).map(({ _score, _permanentlyClosed, ...rest }) => rest);

    res.json({
      specialist,
      specialistReason,
      minRating: ratingBar,
      minReviews: MIN_REVIEWS,
      sortBy: sort,
      radiusMeters: radius,
      page: pageNum,
      // A full page from SerpApi means there is probably another one.
      hasMore: raw.length >= SERPAPI_PAGE_SIZE && pageNum < MAX_PAGE,
      fromCache,
      doctors,
    });
  } catch (err) {
    console.error('Doctor search failed:', err);
    if (err instanceof SerpApiError) {
      return res.status(err.status).json({ error: err.code, message: err.message });
    }
    if (isOverloadedError(err)) {
      return res.status(503).json({
        error: 'ai_overloaded',
        message: 'The AI service is busy right now. Please try again in a moment.',
      });
    }
    if (isQuotaExceededError(err)) {
      return res.status(429).json({
        error: 'ai_quota_exceeded',
        message: 'The AI service has hit its usage limit for now. Please try again later.',
      });
    }
    res.status(500).json({ error: 'doctor_search_failed', message: err.message });
  }
});

// ---------------------------------------------------------------------
// POST /api/doctors/details — full hours, website and a few top reviews
// for one doctor. Only called when the patient opens a doctor's card, so
// the extra SerpApi searches (1 for the place, 1 for reviews) are spent
// on doctors they actually care about, not on every list result.
// ---------------------------------------------------------------------

router.post('/details', async (req, res) => {
  try {
    const { dataId, includeReviews } = req.body;
    // data_id looks like "0x3bae...:0x5a1c..." — reject anything else so
    // arbitrary text can't be forwarded to the upstream API.
    if (typeof dataId !== 'string' || !/^0x[0-9a-f]+:0x[0-9a-f]+$/i.test(dataId)) {
      return res.status(400).json({ error: 'invalid_data_id' });
    }

    const cacheKey = `details|${dataId}|${includeReviews === false ? 0 : 1}`;
    const cached = cacheGet(cacheKey);
    if (cached) return res.json({ ...cached, fromCache: true });

    const placeData = await serpApiGet({
      engine: 'google_maps',
      type: 'place',
      data_id: dataId,
      hl: 'en',
    });
    const place = placeData.place_results || {};
    const hours = normaliseHours(place.operating_hours || place.hours);

    let reviews = [];
    if (includeReviews !== false) {
      try {
        const reviewData = await serpApiGet({
          engine: 'google_maps_reviews',
          data_id: dataId,
          hl: 'en',
          sort_by: 'qualityScore',
        });
        reviews = (Array.isArray(reviewData.reviews) ? reviewData.reviews : [])
          .slice(0, 3)
          .map((r) => ({
            author: r.user?.name || 'Google user',
            rating: typeof r.rating === 'number' ? r.rating : null,
            date: r.date || '',
            text: String(r.extracted_snippet?.original || r.snippet || '').slice(0, 400),
          }))
          .filter((r) => r.text);
      } catch (err) {
        // Reviews are a nice-to-have; the rest of the details still show.
        console.error('Doctor reviews lookup failed:', err.message);
      }
    }

    const body = {
      dataId,
      name: place.title || null,
      address: place.address || null,
      phone: place.phone || null,
      website: place.website || null,
      description: place.description || null,
      rating: typeof place.rating === 'number' ? place.rating : null,
      reviewCount: typeof place.reviews === 'number' ? place.reviews : null,
      openState: place.open_state || null,
      hours,
      reviews,
    };
    cacheSet(cacheKey, body);
    res.json({ ...body, fromCache: false });
  } catch (err) {
    console.error('Doctor details failed:', err);
    if (err instanceof SerpApiError) {
      return res.status(err.status).json({ error: err.code, message: err.message });
    }
    res.status(500).json({ error: 'doctor_details_failed', message: err.message });
  }
});

// Exposed so the mapping helpers can be unit-tested — not used by the app.
router._test = { shapeDoctor, parseOpenState, normaliseHours, zoomForRadius, matchScore, haversineKm };

module.exports = router;

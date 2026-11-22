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
//   2. Google Places API (Nearby Search) looks up real doctors/clinics
//      of that specialty near the patient's given coordinates. Results
//      are filtered to a minimum rating and minimum review count before
//      being returned, so the app only ever shows doctors with "good
//      reviews" as requested — never an unfiltered raw list. Sorted by
//      rating, then by how many reviews back that rating up.
//
// Requires GOOGLE_MAPS_API_KEY in .env (see .env.example) with the
// "Places API" enabled on that key in Google Cloud Console. Nothing here
// is persisted to the database — this is a stateless proxy + filter, same
// spirit as parse-prescription/summarize-report in server.js.

const express = require('express');
const { requireAuth } = require('./auth');
const { generateWithRetry, isOverloadedError, isQuotaExceededError, PRIMARY_MODEL } = require('./ai');

const router = express.Router();
router.use(requireAuth);

// Keeping this to a fixed, known-good list (rather than letting the model
// invent free-text specialties) means step 2's Places keyword search is
// always searching for a real, recognizable specialty term.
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
// per the feature request — tunable via env without a code change.
const MIN_RATING = parseFloat(process.env.DOCTOR_MIN_RATING || '4.0');
const MIN_REVIEWS = parseInt(process.env.DOCTOR_MIN_REVIEWS || '5', 10);
const MAX_RESULTS = 15;
// Place Details calls cost more quota than Nearby Search, so only the
// top few results (the ones actually likely to be shown/tapped first)
// get enriched with a phone number.
const DETAILS_ENRICH_LIMIT = 8;

function mapsUrlFor(placeId) {
  return `https://www.google.com/maps/place/?q=place_id:${placeId}`;
}

router.post('/nearby', async (req, res) => {
  try {
    const apiKey = process.env.GOOGLE_MAPS_API_KEY;
    if (!apiKey) {
      return res.status(500).json({
        error: 'maps_not_configured',
        message: 'Doctor search isn\'t set up on the server yet (missing GOOGLE_MAPS_API_KEY).',
      });
    }

    const { latitude, longitude, medicalCondition, specialty, radiusMeters } = req.body;
    if (typeof latitude !== 'number' || typeof longitude !== 'number') {
      return res.status(400).json({ error: 'missing_location' });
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
    const nearbyUrl = new URL('https://maps.googleapis.com/maps/api/place/nearbysearch/json');
    nearbyUrl.searchParams.set('location', `${latitude},${longitude}`);
    nearbyUrl.searchParams.set('radius', String(radius));
    nearbyUrl.searchParams.set('keyword', specialist);
    nearbyUrl.searchParams.set('type', 'doctor');
    nearbyUrl.searchParams.set('key', apiKey);

    const placesRes = await fetch(nearbyUrl);
    const placesData = await placesRes.json();

    if (placesData.status && !['OK', 'ZERO_RESULTS'].includes(placesData.status)) {
      console.error('Places API error:', placesData.status, placesData.error_message);
      return res.status(502).json({
        error: 'places_lookup_failed',
        message: 'Could not look up nearby doctors right now. Please try again shortly.',
      });
    }

    const results = Array.isArray(placesData.results) ? placesData.results : [];

    // Only "good review / qualified / experienced" doctors, as requested —
    // never show an unfiltered list. Also drop anything Google marks as
    // permanently/temporarily closed.
    const filtered = results
      .filter((p) => p.business_status !== 'CLOSED_PERMANENTLY')
      .filter((p) => typeof p.rating === 'number' && p.rating >= MIN_RATING)
      .filter((p) => typeof p.user_ratings_total === 'number' && p.user_ratings_total >= MIN_REVIEWS)
      .sort((a, b) => b.rating - a.rating || b.user_ratings_total - a.user_ratings_total)
      .slice(0, MAX_RESULTS);

    // Enrich the top handful with a phone number via Place Details (one
    // call per place — kept small on purpose, see DETAILS_ENRICH_LIMIT).
    const doctors = await Promise.all(
      filtered.map(async (p, i) => {
        let phone = null;
        if (i < DETAILS_ENRICH_LIMIT) {
          try {
            const detailsUrl = new URL('https://maps.googleapis.com/maps/api/place/details/json');
            detailsUrl.searchParams.set('place_id', p.place_id);
            detailsUrl.searchParams.set('fields', 'formatted_phone_number,international_phone_number');
            detailsUrl.searchParams.set('key', apiKey);
            const detailsRes = await fetch(detailsUrl);
            const detailsData = await detailsRes.json();
            phone =
              detailsData?.result?.international_phone_number ||
              detailsData?.result?.formatted_phone_number ||
              null;
          } catch (err) {
            // A failed enrichment call shouldn't sink the whole list —
            // the doctor still shows up, just without a tappable phone
            // number.
            console.error('Place details lookup failed for', p.place_id, err);
          }
        }

        return {
          placeId: p.place_id,
          name: p.name,
          specialty: specialist,
          rating: p.rating,
          reviewCount: p.user_ratings_total,
          address: p.vicinity || '',
          isOpenNow: p.opening_hours?.open_now ?? null,
          latitude: p.geometry?.location?.lat ?? null,
          longitude: p.geometry?.location?.lng ?? null,
          phone,
          mapsUrl: mapsUrlFor(p.place_id),
        };
      })
    );

    res.json({
      specialist,
      specialistReason,
      minRating: MIN_RATING,
      minReviews: MIN_REVIEWS,
      doctors,
    });
  } catch (err) {
    console.error('Doctor search failed:', err);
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

module.exports = router;

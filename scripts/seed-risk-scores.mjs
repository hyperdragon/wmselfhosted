/**
 * Seed CII risk scores by calling the getRiskScores API and caching the result.
 * This hydrates the cache so the frontend can display Composite Instability Index data
 * on the Country Instability tab.
 *
 * Usage: node seed-risk-scores.mjs
 * Requires: UPSTASH_REDIS_REST_URL and UPSTASH_REDIS_REST_TOKEN env vars
 */

const REDIS_URL = process.env.UPSTASH_REDIS_REST_URL;
const REDIS_TOKEN = process.env.UPSTASH_REDIS_REST_TOKEN;
const API_URL = process.env.API_URL || 'http://localhost:3000';

if (!REDIS_URL || !REDIS_TOKEN) {
  console.error('ERROR: UPSTASH_REDIS_REST_URL and UPSTASH_REDIS_REST_TOKEN are required');
  process.exit(1);
}

async function redisSet(key, value, ttl = 600) {
  const cmd = ttl ? ['SET', key, JSON.stringify(value), 'EX', String(ttl)] : ['SET', key, JSON.stringify(value)];
  const response = await fetch(`${REDIS_URL}/mset`, {
    method: 'POST',
    headers: { Authorization: `Bearer ${REDIS_TOKEN}` },
    body: JSON.stringify(cmd),
  });
  if (!response.ok) {
    throw new Error(`Redis error: ${response.status}`);
  }
  return response.json();
}

async function seedRiskScores() {
  console.log('=== Risk Scores Seeder ===');
  console.log(`Redis URL: ${REDIS_URL}`);
  console.log(`API URL: ${API_URL}`);

  try {
    // Call the getRiskScores API endpoint
    console.log('\n[*] Fetching risk scores from API...');
    const response = await fetch(`${API_URL}/api/intelligence/v1/get-risk-scores`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({}),
    });

    if (!response.ok) {
      console.error(`API error: ${response.status} ${response.statusText}`);
      console.error(await response.text());
      process.exit(1);
    }

    const riskScores = await response.json();
    console.log(`    ✓ Received ${riskScores.ciiScores?.length || 0} CII scores`);

    if (!riskScores.ciiScores || riskScores.ciiScores.length === 0) {
      console.error('ERROR: No CII scores returned from API');
      process.exit(1);
    }

    // Determine cache key based on methodology version
    const methodologyVersion = riskScores.ciiScores[0]?.methodologyVersion || 'v8';
    const cacheKey = `risk:scores:sebuf:${methodologyVersion}`;
    const staleCacheKey = `risk:scores:sebuf:stale:${methodologyVersion}`;

    // Cache the full response
    console.log(`\n[*] Caching risk scores to Redis...`);
    console.log(`    Key: ${cacheKey}`);
    console.log(`    TTL: 600 seconds`);

    await redisSet(cacheKey, riskScores, 600);
    console.log(`    ✓ Cached`);

    // Also cache to stale key for fallback
    await redisSet(staleCacheKey, riskScores, 3600);
    console.log(`    ✓ Cached to stale key (TTL 3600s)`);

    // Update seed-meta for health tracking
    console.log(`\n[*] Updating seed metadata...`);
    const seedMeta = {
      fetchedAt: Date.now(),
      recordCount: riskScores.ciiScores.length,
    };
    await redisSet('seed-meta:intelligence:risk-scores', seedMeta, 604800);
    console.log(`    ✓ Metadata updated`);

    // Display summary
    console.log(`\n[✓] Risk scores seeded successfully`);
    console.log(`    Countries: ${riskScores.ciiScores.length}`);
    console.log(`    Top country: ${riskScores.ciiScores[0]?.region} (score: ${riskScores.ciiScores[0]?.combinedScore})`);
    if (riskScores.strategicRisks?.length > 0) {
      console.log(`    Strategic Risk: ${riskScores.strategicRisks[0]?.score} (${riskScores.strategicRisks[0]?.level})`);
    }
    console.log(`    Methodology: ${methodologyVersion}`);

  } catch (error) {
    console.error('ERROR:', error.message);
    process.exit(1);
  }
}

seedRiskScores();

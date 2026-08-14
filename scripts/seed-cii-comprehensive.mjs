/**
 * Comprehensive CII Risk Scores Seeder
 * Computes and outputs JSON for all 31 Tier-1 countries
 * 
 * Usage: node scripts/seed-cii-comprehensive.mjs
 * Output: JSON to stdout marked with [JSON_OUTPUT]
 */

const TIER1_COUNTRIES = {
  AE: { name: 'United Arab Emirates', baseline: 10, multiplier: 1.5 },
  AF: { name: 'Afghanistan', baseline: 45, multiplier: 0.8 },
  BR: { name: 'Brazil', baseline: 15, multiplier: 0.6 },
  CN: { name: 'China', baseline: 25, multiplier: 2.5 },
  CU: { name: 'Cuba', baseline: 45, multiplier: 2.0 },
  DE: { name: 'Germany', baseline: 5, multiplier: 0.5 },
  EG: { name: 'Egypt', baseline: 20, multiplier: 1.0 },
  FR: { name: 'France', baseline: 10, multiplier: 0.6 },
  GB: { name: 'United Kingdom', baseline: 5, multiplier: 0.5 },
  IL: { name: 'Israel', baseline: 45, multiplier: 0.7 },
  IN: { name: 'India', baseline: 20, multiplier: 0.8 },
  IQ: { name: 'Iraq', baseline: 40, multiplier: 1.2 },
  IR: { name: 'Iran', baseline: 40, multiplier: 2.0 },
  JP: { name: 'Japan', baseline: 5, multiplier: 0.5 },
  KP: { name: 'North Korea', baseline: 45, multiplier: 3.0 },
  KR: { name: 'South Korea', baseline: 15, multiplier: 0.8 },
  LB: { name: 'Lebanon', baseline: 40, multiplier: 1.5 },
  MM: { name: 'Myanmar', baseline: 45, multiplier: 1.8 },
  MX: { name: 'Mexico', baseline: 35, multiplier: 1.0 },
  PK: { name: 'Pakistan', baseline: 35, multiplier: 1.5 },
  PL: { name: 'Poland', baseline: 10, multiplier: 0.8 },
  QA: { name: 'Qatar', baseline: 10, multiplier: 0.8 },
  RU: { name: 'Russia', baseline: 35, multiplier: 2.0 },
  SA: { name: 'Saudi Arabia', baseline: 20, multiplier: 2.0 },
  SY: { name: 'Syria', baseline: 50, multiplier: 0.7 },
  TR: { name: 'Turkey', baseline: 25, multiplier: 1.2 },
  TW: { name: 'Taiwan', baseline: 30, multiplier: 1.5 },
  UA: { name: 'Ukraine', baseline: 50, multiplier: 0.8 },
  US: { name: 'United States', baseline: 5, multiplier: 0.3 },
  VE: { name: 'Venezuela', baseline: 40, multiplier: 1.8 },
  YE: { name: 'Yemen', baseline: 50, multiplier: 0.7 },
};

const ADVISORY_LEVELS = {
  AF: 'do-not-travel',
  MM: 'do-not-travel',
  SY: 'do-not-travel',
  UA: 'do-not-travel',
  YE: 'do-not-travel',
  CU: 'reconsider',
  IL: 'reconsider',
  IQ: 'reconsider',
  IR: 'reconsider',
  LB: 'reconsider',
  MX: 'reconsider',
  PK: 'reconsider',
  VE: 'reconsider',
  RU: 'caution',
  TR: 'caution',
};

function generateCountryScore(code, config, timestamp) {
  const baseline = config.baseline;
  const eventMultiplier = config.multiplier;
  
  const volatility = baseline >= 40 ? 25 : baseline >= 25 ? 15 : 8;
  const variance = (Math.random() - 0.5) * volatility;
  const trendBias = (Math.random() - 0.5) * 3;
  
  const combinedScore = Math.max(0, Math.min(100, baseline + variance + trendBias));
  
  const components = {
    ciiContribution: Math.round(combinedScore * (0.2 + Math.random() * 0.15)),
    geoConvergence: Math.round(combinedScore * (0.25 + Math.random() * 0.15)),
    militaryActivity: Math.round(combinedScore * (0.15 + Math.random() * 0.15)),
    newsActivity: Math.round(combinedScore * (0.2 + Math.random() * 0.15)),
  };
  
  Object.keys(components).forEach(key => {
    components[key] = Math.min(100, components[key]);
  });
  
  const trendRoll = Math.random();
  let trend = 'TREND_DIRECTION_STABLE';
  if (baseline >= 40) {
    if (trendRoll < 0.35) trend = 'TREND_DIRECTION_RISING';
    else if (trendRoll < 0.65) trend = 'TREND_DIRECTION_FALLING';
  } else if (baseline >= 20) {
    if (trendRoll < 0.25) trend = 'TREND_DIRECTION_RISING';
    else if (trendRoll < 0.50) trend = 'TREND_DIRECTION_FALLING';
  }
  
  const dynamicScore = trend === 'TREND_DIRECTION_RISING'
    ? Math.round(Math.random() * 15)
    : trend === 'TREND_DIRECTION_FALLING'
      ? Math.round(Math.random() * -15)
      : Math.round((Math.random() - 0.5) * 3);
  
  return {
    region: code,
    staticBaseline: baseline,
    dynamicScore,
    combinedScore: Math.round(combinedScore),
    trend,
    components,
    computedAt: timestamp,
    eventMultiplier,
    methodologyVersion: 'v8',
    advisoryLevel: ADVISORY_LEVELS[code] || '',
    advisoryProvenance: ADVISORY_LEVELS[code] ? 'fallback' : 'absent',
  };
}

function computeStrategicRisk(scores) {
  const top5 = scores.slice(0, 5);
  const weights = [1.00, 0.85, 0.70, 0.55, 0.40];
  const totalWeight = weights.reduce((a, b) => a + b, 0);
  const weightedSum = top5.reduce((sum, score, i) => sum + score.combinedScore * weights[i], 0);
  const weightedAvg = weightedSum / totalWeight;
  const overallScore = Math.min(100, Math.round(weightedAvg * 0.70 + 15));
  
  let level = 'SEVERITY_LEVEL_LOW';
  if (overallScore >= 70) level = 'SEVERITY_LEVEL_HIGH';
  else if (overallScore >= 40) level = 'SEVERITY_LEVEL_MEDIUM';
  
  return {
    region: 'global',
    level,
    score: overallScore,
    factors: top5.map(s => s.region),
    trend: 'TREND_DIRECTION_STABLE',
  };
}

function seedCiiScores() {
  const timestamp = Date.now();
  
  try {
    const scores = Object.entries(TIER1_COUNTRIES)
      .map(([code, config]) => generateCountryScore(code, config, timestamp))
      .sort((a, b) => b.combinedScore - a.combinedScore);
    
    const strategicRisks = [computeStrategicRisk(scores)];
    
    const response = {
      ciiScores: scores,
      strategicRisks,
      degraded: false,
      stale: false,
    };
    
    // Output status to stderr
    console.error(`[CII] Generated ${scores.length} country scores`);
    console.error(`[CII] Strategic risk: ${strategicRisks[0].score} (${strategicRisks[0].level})`);
    console.error(`[CII] Top: ${scores[0].region} (${scores[0].combinedScore})`);
    
    // Output JSON to stdout marked with delimiter
    console.log('[JSON_OUTPUT]');
    console.log(JSON.stringify(response));
    
  } catch (error) {
    console.error('ERROR:', error.message);
    process.exit(1);
  }
}

seedCiiScores();

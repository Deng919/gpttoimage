import {
  readFileSync,
  readdirSync,
  statSync,
} from 'node:fs';
import os from 'node:os';
import path from 'node:path';

const MODEL_DESCRIPTION = 'Optional upstream model id. When omitted, gpttoimage dynamically selects a current eligible Codex text model. An explicitly supplied model is used exactly and is never replaced.';

function compareOrdinal(left, right) {
  if (left < right) return -1;
  if (left > right) return 1;
  return 0;
}

function readCatalog(pathname) {
  try {
    const bytes = readFileSync(pathname);
    const text = new TextDecoder('utf-8', { fatal: true }).decode(bytes);
    const document = JSON.parse(text);
    if (!document || typeof document !== 'object' || !Array.isArray(document.models)) return null;
    return {
      path: pathname,
      mtimeMs: statSync(pathname).mtimeMs,
      models: document.models,
    };
  } catch {
    return null;
  }
}

function resolveCatalogs(env) {
  const override = env.GPTTOIMAGE_MODEL_CATALOG;
  if (override) {
    if (!path.isAbsolute(override)) {
      throw new Error('Model catalog override must be an absolute path.');
    }
    const catalog = readCatalog(override);
    if (!catalog) throw new Error('No valid Codex model catalog is available.');
    return [catalog];
  }

  const codexHome = env.CODEX_HOME
    || path.join(env.USERPROFILE || os.homedir(), '.codex');
  let entries;
  try {
    entries = readdirSync(codexHome, { withFileTypes: true });
  } catch {
    return [];
  }
  return entries
    .filter((entry) => entry.isFile() && entry.name.endsWith('-model-catalog.json'))
    .map((entry) => readCatalog(path.join(codexHome, entry.name)))
    .filter(Boolean);
}

function isEligibleTextModel(entry) {
  if (!entry || typeof entry !== 'object') return false;
  if (typeof entry.slug !== 'string' || entry.slug.trim() === '') return false;
  if (entry.visibility !== 'list' || entry.supported_in_api !== true) return false;
  if (Object.hasOwn(entry, 'input_modalities')) {
    if (!Array.isArray(entry.input_modalities) || !entry.input_modalities.includes('text')) return false;
  }
  if (/^(?:gpt-image-|dall-e-)/i.test(entry.slug)) return false;
  if (entry.slug === 'codex-auto-review') return false;
  return true;
}

function compareModelPriority(left, right) {
  const leftPriority = Number.isFinite(left.priority) ? left.priority : Number.POSITIVE_INFINITY;
  const rightPriority = Number.isFinite(right.priority) ? right.priority : Number.POSITIVE_INFINITY;
  return leftPriority - rightPriority || compareOrdinal(left.slug, right.slug);
}

export function loadDynamicModelCandidates(env = process.env) {
  const catalogs = resolveCatalogs(env);
  if (catalogs.length === 0) {
    throw new Error('No valid Codex model catalog is available.');
  }
  catalogs.sort((left, right) => right.mtimeMs - left.mtimeMs || compareOrdinal(left.path, right.path));

  const seen = new Set();
  const candidates = catalogs[0].models
    .filter(isEligibleTextModel)
    .sort(compareModelPriority)
    .map((entry) => entry.slug)
    .filter((slug) => {
      if (seen.has(slug)) return false;
      seen.add(slug);
      return true;
    });

  if (candidates.length === 0) {
    throw new Error('The current Codex model catalog contains no eligible chat models.');
  }
  return candidates;
}

export function isUnsupportedModelResult(result, model) {
  if (result?.isError !== true) return false;
  const text = (result.content || [])
    .filter((item) => item?.type === 'text' && typeof item.text === 'string')
    .map((item) => item.text)
    .join('\n');
  return text.includes(`The '${model}' model is not supported when using Codex with a ChatGPT account.`);
}

export function rewriteToolsList(result) {
  const clone = structuredClone(result);
  const chat = clone?.tools?.find((tool) => tool?.name === 'chat');
  const model = chat?.inputSchema?.properties?.model;
  if (model) model.description = MODEL_DESCRIPTION;
  return clone;
}

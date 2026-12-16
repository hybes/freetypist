import { captureException, errorAttributes, isVisitorNetworkFailure, log } from '../browser.mjs';

const examples = {
  completion: { before: 'Hi Sam,\nThanks for ', suggestion: 'sending that over.', description: 'FreeTypist suggests “sending that over.” after “Thanks for”. Tab accepts the suggestion.' },
  spelling: { before: 'I’ll definately be there in ten minutes', target: 'definately', correction: 'definitely', description: 'Tab changes “definately” to “definitely” and leaves the cursor after “in ten minutes”.' },
  emoji: { before: 'Ready for launch :rocket:', target: ':rocket:', correction: '🚀', description: 'Tab replaces “:rocket:” with 🚀.' },
};
let selected = 'completion';
const reducedMotion = matchMedia('(prefers-reduced-motion: reduce)');
let playing = !reducedMotion.matches;
let phase = 'suggestion';
let characters = 0;
let visible = !('IntersectionObserver' in window);
let timer;
const demo = document.querySelector('.example');
const typed = document.querySelector('#example-typed');
const ghost = document.querySelector('#example-ghost');
const hint = document.querySelector('#example-hint');
const accept = document.querySelector('#example-accept');
const play = document.querySelector('#example-play');
const description = document.querySelector('#example-description');
const toolbar = document.querySelector('.toolbar');
const choices = document.querySelectorAll('[data-example]');

function render() {
  const example = examples[selected];
  const accepted = phase === 'accepted';
  const suggesting = phase === 'suggestion' || phase === 'pressing';
  const result = example.target ? example.before.replace(example.target, example.correction) : example.before + example.suggestion;
  const input = phase === 'typing' ? Array.from(example.before).slice(0, characters).join('') : example.before;
  if (suggesting && example.target) {
    const start = example.before.indexOf(example.target);
    const replacement = document.createElement('span');
    replacement.className = 'replacement';
    replacement.textContent = example.target;
    typed.textContent = example.before.slice(0, start);
    typed.append(replacement, example.before.slice(start + example.target.length));
    const correction = document.createElement('strong');
    correction.textContent = example.correction;
    hint.textContent = example.target + ' → ';
    hint.append(correction);
  } else {
    typed.textContent = accepted ? result : input;
    hint.textContent = accepted ? 'Accepted with Tab' : 'Accept suggestion';
  }
  ghost.textContent = suggesting ? (example.suggestion || '') : '';
  description.textContent = accepted ? result : example.description;
  accept.firstElementChild.textContent = accepted ? 'Replay' : 'Tab';
  accept.classList.toggle('is-pressed', phase === 'pressing');
  demo.dataset.playing = String(playing);
  demo.dataset.phase = phase;
  play.setAttribute('aria-label', playing ? 'Pause automatic examples' : 'Play automatic examples');
  choices.forEach(button => button.setAttribute('aria-pressed', String(button.dataset.example === selected)));
}

function queue() {
  clearTimeout(timer);
  if (!playing || !visible || document.hidden) return;
  const delay = { typing: 65, suggestion: 3800, pressing: 180, accepted: 1800 }[phase];
  timer = setTimeout(advance, delay);
}

function advance() {
  if (phase === 'typing') {
    characters++;
    if (characters >= Array.from(examples[selected].before).length) phase = 'suggestion';
  } else if (phase === 'suggestion') {
    phase = 'pressing';
  } else if (phase === 'pressing') {
    phase = 'accepted';
  } else {
    const names = Object.keys(examples);
    selected = names[(names.indexOf(selected) + 1) % names.length];
    phase = 'typing';
    characters = 0;
  }
  render();
  queue();
}

function pause(nextPhase) {
  playing = false;
  phase = nextPhase;
  render();
  queue();
}

accept.addEventListener('click', () => pause(phase === 'accepted' ? 'suggestion' : 'accepted'));
play.addEventListener('click', () => {
  if (playing) return pause(phase === 'accepted' ? 'accepted' : 'suggestion');
  playing = true;
  render();
  queue();
});
choices.forEach(button => button.addEventListener('click', () => {
  selected = button.dataset.example;
  pause('suggestion');
}));
reducedMotion.addEventListener('change', event => {
  if (event.matches) pause('suggestion');
});
document.addEventListener('visibilitychange', queue);
if ('IntersectionObserver' in window) {
  new IntersectionObserver(entries => {
    visible = entries[0].isIntersecting;
    queue();
  }, { threshold: 0.15 }).observe(demo);
}
render();
accept.hidden = toolbar.hidden = false;
queue();

const download = document.querySelector('#download');
const status = document.querySelector('#release-status');
const releaseStarted = performance.now();
let releaseStatus;

async function fetchRelease() {
  releaseStatus = undefined;
  let signal, deadline;
  if (typeof globalThis.AbortSignal?.timeout === 'function') {
    signal = AbortSignal.timeout(10000);
  } else if (typeof AbortController === 'function') {
    const controller = new AbortController();
    signal = controller.signal;
    deadline = setTimeout(() => controller.abort(), 10000);
  }
  try {
    const response = await fetch('/release.json', { cache: 'no-store', signal });
    releaseStatus = response.status;
    if (!response.ok) throw new Error(`Release details returned HTTP ${response.status}`);
    return await response.json();
  } catch (error) {
    // Older browsers report our deadline as AbortError, just like a dropped connection.
    if (signal?.aborted) throw new DOMException('Release details timed out', 'TimeoutError');
    throw error;
  } finally {
    clearTimeout(deadline);
  }
}

function transientFailure(error) {
  return error?.name === 'TimeoutError' || releaseStatus === 408 || releaseStatus === 429 || releaseStatus >= 500;
}

fetchRelease().catch(async error => {
  if (!transientFailure(error)) throw error;
  await new Promise(resolve => setTimeout(resolve, 300));
  return fetchRelease();
}).then(release => {
  const minimum = release.minimumSystemVersion.replace(/\.0$/, '');
  status.textContent = `Apple silicon · macOS ${minimum}+ · v${release.version} · ${Math.round(release.size / 1e6)} MB`;
  document.querySelector('#notarised').hidden = !release.notarised;
}).catch(error => {
  const duration = Math.round(performance.now() - releaseStarted);
  const reason = releaseStatus && releaseStatus >= 400 ? `HTTP ${releaseStatus}` : `${error?.name}: ${error?.message}`;
  // The visitor's connection dropping is not our fault: info, and no issue.
  const offline = isVisitorNetworkFailure(error);
  log[offline ? 'info' : 'warn'](`release: download details unavailable in the browser, ${reason} (${duration} ms)`, {
    ...errorAttributes(error), 'url.path': '/release.json', 'http.response.status_code': releaseStatus,
    'duration_ms': duration, 'page.url': location.href, online: navigator.onLine,
  });
  // /download validates the release independently if the metadata request stalls or fails temporarily.
  if (transientFailure(error)) return;
  if (!offline) captureException(error, { tags: { operation: 'release_metadata' } });
  status.textContent = 'Please try again in a few minutes.';
  download.textContent = 'Download unavailable';
  download.setAttribute('aria-disabled', 'true');
  download.removeAttribute('href');
});

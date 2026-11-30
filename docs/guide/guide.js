const chapters = [...document.querySelectorAll('.chapter')];
const navigation = document.querySelector('nav[aria-label="Walkthrough chapters"]');
const chapterLinks = [...navigation.querySelectorAll('a')];
const next = document.querySelector('.next');
const robot = document.querySelector('.robot');
const motion = document.querySelector('.motion');
const systemMotion = window.matchMedia('(prefers-reduced-motion: reduce)');
const viewer = document.querySelector('#image-viewer');
const largeImage = document.querySelector('#large-image');
let activeChapter;
let animationEnabled = true;
let imageOpener;

function updateMotion() {
  document.body.dataset.motion = animationEnabled && !systemMotion.matches ? 'on' : 'off';
  motion.hidden = systemMotion.matches;
  motion.textContent = animationEnabled ? 'Pause motion' : 'Enable motion';
}
function showChapter(id, animate = true) {
  const selected = chapters.find(chapter => chapter.id === id);
  if (!selected) return;
  activeChapter = selected;
  for (const chapter of chapters) {
    chapter.hidden = chapter !== selected;
    if (chapter.hidden) chapter.querySelectorAll('video').forEach(video => video.pause());
  }
  for (const link of chapterLinks) {
    if (link.hash === '#' + selected.id) link.setAttribute('aria-current', 'step');
    else link.removeAttribute('aria-current');
  }
  const index = chapters.indexOf(selected);
  const following = chapterLinks[(index + 1) % chapterLinks.length];
  next.textContent = index === chapterLinks.length - 1 ? 'Back to walkthrough' : 'Next · ' + following.textContent;
  if (animate && document.body.dataset.motion === 'on') {
    selected.classList.remove('shown');
    robot.classList.remove('nod');
    void selected.offsetWidth;
    selected.classList.add('shown');
    robot.classList.add('nod');
  }
}
for (const chapter of chapters) {
  const figures = [...chapter.querySelectorAll('figure')];
  const switches = chapter.querySelector('.switches');
  if (!switches) continue;
  const buttons = [...switches.querySelectorAll('button')];
  function selectView(index) {
    figures.forEach((figure, position) => {
      figure.hidden = index !== position;
      if (figure.hidden) figure.querySelectorAll('video').forEach(video => video.pause());
    });
    buttons.forEach((button, position) => button.setAttribute('aria-pressed', String(position === index)));
  }
  switches.hidden = false;
  buttons.forEach((button, index) => button.addEventListener('click', () => selectView(index)));
  selectView(0);
}
// Keep the chapter navigation stationary while preserving shareable URLs and Back.
for (const link of [...chapterLinks, document.querySelector('.brand')]) {
  link.addEventListener('click', event => {
    if (event.button !== 0 || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return;
    event.preventDefault();
    if (location.hash !== link.hash) history.pushState(null, '', link.hash);
    showChapter(link.hash.slice(1));
  });
}
navigation.addEventListener('keydown', event => {
  const index = chapterLinks.indexOf(event.target);
  if (index < 0) return;
  let target;
  switch (event.key) {
    case 'ArrowRight': target = chapterLinks[(index + 1) % chapterLinks.length]; break;
    case 'ArrowLeft': target = chapterLinks[(index - 1 + chapterLinks.length) % chapterLinks.length]; break;
    case 'Home': target = chapterLinks[0]; break;
    case 'End': target = chapterLinks[chapterLinks.length - 1]; break;
    default: return;
  }
  event.preventDefault();
  target.focus();
  target.click();
});
function chapterFromURL() {
  const hash = location.hash.slice(1);
  if (hash === 'save') return 'capture';
  if (hash === 'settings') return 'controls';
  return chapters.some(chapter => chapter.id === hash) ? hash : chapters[0].id;
}
function showLocation() {
  const id = chapterFromURL();
  if (activeChapter?.id !== id) showChapter(id);
}
window.addEventListener('hashchange', showLocation);
window.addEventListener('popstate', showLocation);
next.addEventListener('click', () => {
  const following = chapterLinks[(chapters.indexOf(activeChapter) + 1) % chapters.length];
  following.click();
  following.focus({ preventScroll: true });
});
next.hidden = false;
for (const button of document.querySelectorAll('.image-open')) {
  button.addEventListener('click', () => {
    const source = button.querySelector('img');
    imageOpener = button;
    largeImage.src = source.currentSrc || source.src;
    largeImage.alt = source.alt;
    document.querySelector('#image-title').textContent = source.alt;
    viewer.showModal();
    document.querySelector('.close').focus();
  });
}
viewer.querySelector('.close').addEventListener('click', () => viewer.close());
viewer.addEventListener('click', event => { if (event.target === viewer) viewer.close(); });
viewer.addEventListener('close', () => { largeImage.removeAttribute('src'); imageOpener?.focus(); });
systemMotion.addEventListener('change', updateMotion);
motion.addEventListener('click', () => { animationEnabled = !animationEnabled; updateMotion(); });
updateMotion();
showChapter(chapterFromURL(), false);

// Runs on the page where someone approves an assistant. Sign-in itself is Firebase's.
const $ = (id) => document.getElementById(id);
const auth = firebase.auth();
const say = (text = '') => { $('message').textContent = text; };
const WORDS = {
  'auth/invalid-phone-number': 'Enter your number with its country code, such as +1, +44 or +91.',
  'auth/invalid-verification-code': "That code isn't right. Check the text message and try again.",
  'auth/code-expired': 'That code has expired. Ask for a new one.',
  'auth/too-many-requests': 'Too many tries. Wait a few minutes and try again.',
  'auth/popup-blocked': 'Your browser blocked the Google window. Allow pop-ups for this page and try again.',
};
/** Runs one action at a time and shows a plain message when it fails. */
const act = (button, run) => async (event) => {
  event.preventDefault();
  say();
  button.disabled = true;
  try {
    await run();
  } catch (e) {
    if (e.code !== 'auth/popup-closed-by-user' && e.code !== 'auth/cancelled-popup-request') say(WORDS[e.code] ?? e.shown ?? 'Something went wrong. Check your connection and try again.');
  } finally {
    button.disabled = false;
  }
};

let sent, captcha;
auth.onAuthStateChanged((user) => {
  $('signed-in').hidden = !user;
  $('signed-out').hidden = !!user;
  if (user) $('who').textContent = user.phoneNumber ?? user.email ?? user.displayName ?? 'your account';
});
$('phone-form').addEventListener('submit', act($('phone-form').querySelector('button'), async () => {
  captcha ??= new firebase.auth.RecaptchaVerifier('captcha', { size: 'invisible' });
  sent = await auth.signInWithPhoneNumber($('phone').value.replace(/[\s().-]/g, ''), captcha);
  $('code-form').hidden = false;
  $('code').focus();
}));
$('code-form').addEventListener('submit', act($('code-form').querySelector('button'), () => sent.confirm($('code').value.trim())));
$('google').addEventListener('click', act($('google'), () => auth.signInWithPopup(new firebase.auth.GoogleAuthProvider())));
$('switch').addEventListener('click', act($('switch'), () => auth.signOut()));
$('deny').addEventListener('click', () => location.assign($('deny').dataset.to));
$('allow').addEventListener('click', act($('allow'), async () => {
  const r = await fetch('/oauth/authorize', {
    method: 'POST', headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ request: Object.fromEntries(new URLSearchParams(location.search)), idToken: await auth.currentUser.getIdToken() }),
  });
  const body = await r.json();
  if (!r.ok) throw { shown: body.error_description };
  location.assign(body.redirect);
}));

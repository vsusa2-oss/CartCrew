// Carries the invitation through the Play Store, so the app can open it after the install.
const token = location.pathname.split('/')[2] ?? '';
if (/^[\w-]{20,100}$/.test(token)) document.getElementById('store').href += `&referrer=${encodeURIComponent(`join=${token}`)}`;

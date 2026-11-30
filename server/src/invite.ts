// The web page an invite link opens: a button that opens the app, and the code to type in for people
// who have to install it first. No scripts, so the strict content-security-policy it is served with holds.

const escapeHTML = (s: string) =>
  s.replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[c]!);

const STYLE = `
  :root { color-scheme: dark; }
  * { box-sizing: border-box; }
  body { margin: 0; min-height: 100vh; display: grid; place-items: center; padding: 28px 20px;
    background: #0A1028; color: #E9E2CF; font-family: Baskerville, "Libre Baskerville", Georgia, serif; }
  main { width: 100%; max-width: 420px; text-align: center; border: 1px solid #6E5A2E; padding: 36px 26px;
    outline: 1px solid rgba(226, 182, 89, 0.3); outline-offset: -6px; }
  .eyebrow { font: 600 11px/1 -apple-system, "Helvetica Neue", Arial, sans-serif; letter-spacing: 2.2px;
    text-transform: uppercase; color: #E2B659; margin: 0 0 18px; }
  h1 { font-family: Didot, "Bodoni 72", Georgia, serif; font-weight: 400; font-size: 30px; line-height: 1.2;
    margin: 0 0 14px; text-wrap: balance; }
  p { font-size: 17px; line-height: 1.5; margin: 0 0 22px; color: #C9C2B0; }
  .code { font: 600 30px/1 ui-monospace, Menlo, monospace; letter-spacing: 6px; color: #E2B659;
    border: 1px dashed #6E5A2E; padding: 16px 10px; margin: 0 0 24px; }
  a.button { display: block; padding: 17px 14px; margin: 0 0 12px; text-decoration: none;
    font: 600 14px/1 -apple-system, "Helvetica Neue", Arial, sans-serif; letter-spacing: 1.6px; text-transform: uppercase; }
  a.primary { background: #E2B659; color: #1B1405; }
  a.secondary { border: 1px solid #6E5A2E; color: #E2B659; }
  a.button:focus-visible { outline: 2px solid #fff; outline-offset: 3px; }
  small { display: block; font-size: 14px; line-height: 1.5; color: #8F8A7C; margin-top: 18px; }
`;

function shell(title: string, body: string): string {
  return `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="robots" content="noindex">
<title>${title}</title>
<style>${STYLE}</style>
</head>
<body>
<main>
      ${body}
</main>
</body>
</html>
`;
}

/** The page an "add me" link opens: there is no code to type, so someone without the app installs it and taps the link again. */
export function friendPage(o: { code: string | null; inviter: string | null; appStoreURL: string }): string {
  const store = o.appStoreURL
    ? `<a class="button secondary" href="${escapeHTML(o.appStoreURL)}">Get the app</a>`
    : "";
  const body = o.code && o.inviter
    ? `<p class="eyebrow">As Fate</p>
      <h1>${escapeHTML(o.inviter)} wants to read the cards with you</h1>
      <p>Add each other in As Fate to see each other's card of the day and start a reading for two in one tap.</p>
      <a class="button primary" href="asfate://friend/${o.code}">Open in As Fate</a>
      ${store}
      <small>No app yet? Install As Fate, then open this link again.</small>`
    : `<p class="eyebrow">As Fate</p>
      <h1>This link is no longer open</h1>
      <p>Ask your friend to send a new one.</p>
      ${store}`;
  return shell(o.inviter ? `${escapeHTML(o.inviter)} wants to add you on As Fate` : "As Fate", body);
}

export function invitePage(o: { code: string | null; inviter: string | null; appStoreURL: string }): string {
  const store = o.appStoreURL
    ? `<a class="button secondary" href="${escapeHTML(o.appStoreURL)}">Get the app</a>`
    : "";

  const body = o.code && o.inviter
    ? `<p class="eyebrow">A reading for two</p>
      <h1>${escapeHTML(o.inviter)} drew a card and saved one for you</h1>
      <p>Draw yours in As Fate, and the psychic reads the two cards together.</p>
      <div class="code" aria-label="Invite code">${o.code}</div>
      <a class="button primary" href="asfate://pair/${o.code}">Open in As Fate</a>
      ${store}
      <small>No app yet? Install As Fate, tap “Read with a friend”, then “I have a code” and type the code above.</small>`
    : `<p class="eyebrow">A reading for two</p>
      <h1>This invitation is no longer open</h1>
      <p>It may have expired, or someone has already joined. Ask your friend to send a new one.</p>
      ${store}`;

  return shell(o.inviter ? `${escapeHTML(o.inviter)} invited you to a reading` : "As Fate", body);
}

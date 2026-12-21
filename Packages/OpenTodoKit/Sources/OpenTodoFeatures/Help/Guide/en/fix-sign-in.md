<!-- keywords: login failed, token invalid, sign in again, expired, unreachable, cloudflare blocking, session, 401, certificate, not working, oidc, passkey, identity provider, pocketid, passphrase, recovery key, unlock, encrypted account -->

# Fix sign-in problems

Most problems come from the address, the token or an expired Cloudflare login. Your tasks and unsent changes stay on the device while you fix them.

## Dayline doesn't find the server

1. Open the same address in this device's browser.
2. If it doesn't load there either, the server or your network is the problem.
3. Check the address in Dayline. Public servers need `https://`.
4. For a server at home, connect to your home network and allow Dayline to use the local network in the system settings.

## The token doesn't work

Copy the token again, without spaces before or after it. If Dayline says **This token can't sync**, create a new one in the OpenTodo web app with *Full access* for all workspaces.

## Dayline asks you to sign in again

With Cloudflare Access, your login ends after a time that the server's owner sets. Choose **Sign In** in the message and log in once more. Changes you made in the meantime are sent afterwards.

## Passkeys or your own provider don't work

Choose **Continue in Browser**. It works with every sign-in method of your server. Passkeys and Google don't work in the login inside the app, so a provider that signs in with passkeys, such as PocketID, needs the browser. Cloudflare may then ask you in the browser to confirm the sign-in.

## The browser page is stuck

Reload the page in the browser. You can also cancel and choose **Sign In with Email Code**, which stays inside the app. Google and passkeys work only in the browser.

## Cloudflare blocks the app

If you see **Cloudflare is blocking the app**, only the server's owner can fix it. They need a rule that lets the OpenTodo API through.

## Your account uses end-to-end encryption

Version 1.0 signs in but shows a placeholder for encrypted text. See [What leaves your device](privacy.md).

Version 1.1 is in development and hasn't been released. It's planned to ask for the passphrase or recovery key from the OpenTodo web app after you sign in. If you cancel, you can try again or sign out. Dayline can't reset a forgotten passphrase. Use your recovery key or the web app.

If you used an encrypted account with an earlier version, let waiting changes sync before you sign out and sign in again. Never delete the app or its data to get past the unlock.

Still stuck? [Get support](get-support.md).

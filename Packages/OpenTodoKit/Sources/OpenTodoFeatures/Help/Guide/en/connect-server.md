<!-- keywords: login, sign in, api token, cloudflare, url, account, http, https, service token, sign out, oidc, passkey, identity provider, pocketid, keycloak, authentik, switch server, add server, combined lists -->

# Connect your server

You need two things: the address you use to open OpenTodo in a browser, and an API token from the OpenTodo web app.

If you use end-to-end encryption, have the passphrase or recovery key from the OpenTodo web app ready. Dayline asks for it after you sign in and in each new session. [What leaves your device](privacy.md) explains what's encrypted and what isn't available for encrypted accounts.

## Create a token

1. Open OpenTodo in your browser.
2. Go to *Settings › Integrations › API tokens*.
3. Create a token with *Full access* and copy it. A read-only token can't save your changes.

## Sign in

1. In Dayline, choose **Connect a Server**.
2. Enter the **Server address**, for example `opentodo.example.com`, and choose **Continue**.
3. Paste your token under **API Token** and choose **Sign In**.

> [!IMPORTANT]
> Dayline supports `http://` only on local networks. HTTP sends your token and tasks without encryption. Use HTTPS whenever possible. For HTTP, check the address on the token screen and allow the connection only on a trusted network. If you go back to the address screen, Dayline asks again.

Dayline then loads a copy of your tasks onto this device. Repeat these steps on each iPhone, iPad or Mac. Apple Watch uses the account selected on your iPhone.

## If Cloudflare Access protects your server

Dayline notices the protection and asks how to get past it. **Continue in Browser** opens the login in your browser. It works with every sign-in method of your server, such as Google, GitHub, passkeys or your own identity provider like PocketID, Authentik or Keycloak. **Sign In with Email Code** opens the login inside the app, for a one-time PIN by email. With a service token from the server's owner, choose **Use Service Token**. You still need your OpenTodo token afterwards.

## Use several servers

On iPhone and iPad, open **Settings** › **Account & Server** and choose **Add Server…**. On the Mac, choose *File* › **Add Server…**. Then sign in the same way. Dayline opens the new server right away.

To switch, use the menu with your servers. [Find your way around](find-your-way.md) shows where it is. Switching to another server changes all windows. Changes that haven't synced still belong to their server. They stay on this device until Dayline syncs that server, for example when you select it again.

Timed reminders can come from all your servers, whichever one is selected. If **Reminders** is on and notifications are allowed, Dayline also syncs your other servers when you open it and when the system lets it refresh in the background, but not continuously. This covers only accounts without encryption where you're still signed in. [Get reminders](reminders.md) explains more.

**Manage Servers…** in the menu with your servers opens **Settings** › **Account & Server** with all of them. There you can sign in again or give a server a name of your own. These names stay on this device and change nothing on the server.

**Combined Lists** shows tasks from several servers together. On iPhone and iPad, open it from the same menu, on the Mac under **Favorites** in the sidebar or from the *View* menu. You need at least two servers, and the selected account can't use encryption. Encrypted accounts are never included. If a server needs a new sign-in, its tasks stay hidden until you select it and sign in again.

Choose a list such as Inbox or Upcoming, or search for a task. New View saves a selection of workspaces under a name of your own. While that view is selected, lists and search cover only those workspaces. Views stay on this device.

Servers that aren't selected appear as Local copy with the time of their last sync. Refresh reads these copies again but doesn't contact the servers. Opening a task from another server switches all windows to that server, which then syncs.

To add a task, choose New Task and pick a server and workspace. If you've set **Default for New Tasks** under **Settings** › **Quick Add** or only one workspace is shown, Quick Add opens there directly. Adding to another server also switches all windows. Before you type, check the server and workspace at the top. You can change them only while Quick Add is empty.

## Sign out

To remove an account, switch to its server and let waiting changes sync. Then choose **Sign Out…** under **Settings** › **Account & Server**. With several servers, first select the open one in the list there. Only this account and its copy on this device are removed. What's already on the server stays there, and your other servers stay connected. Dayline warns you first if some changes haven't been sent.

> [!IMPORTANT]
> Signing out also deletes projects that exist only on this device. After a server restore, Dayline may be unable to confirm that a project you owned and shared is still yours. It then keeps the project on this device without sending or deleting anything in it, even after you dismiss the message. This copy can be the only one, even if no changes are waiting. See [Fix sync problems](fix-sync.md).

When you switch between connected servers, each copy stays on this device. But if you sign in again with a token from another account and confirm the switch, that account replaces the current one. Dayline then deletes the replaced account's copy, just as when you sign out.

Signing in fails? See [Fix sign-in problems](fix-sign-in.md).

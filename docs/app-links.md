# Links to other apps

Issue #120. A note, a comment or a task's origin can hold a link into another app, such as `zotero://select/items/ABC` or `mid:1234@example.com`. Dayline on iPhone, iPad and Mac opens such a link only when the account's list allows the app, and asks first on each device. Every other link stays text. The rules are the server's, so an account's list means the same in Dayline and in the web app ([upstream's description](https://github.com/OpenTodoApp/OpenTodo/blob/main/docs/app-links.md)).

## The list

- `user_prefs.app_link_schemes`, a synced string field that holds a JSON array: `"[\"zotero\",\"obsidian:open\"]"`, `""` when it is empty. It is empty until the person adds an app. The server refuses any other type.
- At most 20 entries. An entry is a scheme (`zotero`) or a scheme and the one action that may open (`obsidian:open` allows `obsidian://open?…` but not `obsidian://new?…`).
- Reading leaves out entries that may not be on a list, takes the first 20 and never writes. A value that cannot be read, or is still encrypted, allows nothing and is never overwritten.
- A change is one ordinary op, local first and last writer wins, like the other preferences (`SyncedUserPreference.queue`). It works offline.
- **Settings › Privacy › Links to Other Apps** shows and changes it.

## Never opened

`AppLink` holds the grammar. An address is refused, whatever the list says, when

- its scheme is `javascript`, `data`, `vbscript`, `file`, `blob`, `about`, `filesystem`, `view-source`, `intent`, `opentodo`, `chrome`, `chrome-extension`, `moz-extension`, `resource`, `jar`, `ms-appx`, `ms-appx-web`, `ms-msdt`, `search-ms`, `search`, `ms-officecmd` or `jnlp`, or starts with `ms-cxh`. `http`, `https` and `mailto` have rules of their own;
- its scheme starts with `opentodo-`. This is Dayline's own addition: its widgets and its displayed links use such schemes internally;
- it has a space, a control character or an invisible one, such as a text direction override, anywhere;
- it is longer than 2,048 bytes, or its scheme is longer than 32 characters.

## Asking first

Every time before a link opens, a sheet shows the whole address and offers **Open** and **Cancel**, until the question is turned off for its entry. **Don't ask again** remembers the choice for that entry, on that device, for that account:

- It is kept in the account's local database (`sync_meta`, `app_links_trusted`), is never sent, and goes with the account's local data on sign-out.
- It belongs to the list entry, so a choice for `obsidian:open` does not cover all of `obsidian`.
- **Ask before opening on this device** in Settings takes it back.
- Removing the entry forgets it, on this device at once and on others when they receive the removal. The store checks every winning list in a sync transaction, even if a later change on the same page adds the entry again and no window is open. If a server only sends the final list, Dayline cannot infer an intermediate removal.
- When saving “Don’t ask again”, Dayline checks the current list again after the write. A removal during the write cancels opening. If the device could only read the list, an allowed link still opens once.

The address shown is exactly the one the system gets, with every character outside ASCII percent-encoded, so it cannot imitate another address.

## Where links open

| Place | What becomes a link |
|---|---|
| Notes | `[text](address)` and `![text](address)`. An address on its own, or in `<…>`, stays text. |
| Comments | The same. Before this change a comment handed any custom scheme straight to the system; now only web, mail and allowed app links are links. |
| Origin | `url` of an origin of any kind. An origin of kind `url` is named by its `id`, else after the app ("Zotero"). |
| Attachments | Not yet: Dayline neither shows nor adds attachments. They should use `opensAppLinks(_:)` when they arrive. |

The Watch app shows none of these.

## How it is built

- `AppLink`, `AppLinkEntry`, `AppLinkSettings` (OpenTodoModel): grammar, list, decision, stored values. No other part judges an address.
- `Repository.appLinks()`, `currentAppLinks()`, `changeAppLinks(_:)`: the list with this device's choices. A change to both is one transaction.
- `AppLinksModel` (OpenTodoFeatures): decides on the stored list when a link is activated and again when **Open** is chosen, so an app taken off the list elsewhere does not open from a screen that has not caught up. In Settings a change shows at once. A list that was read before the change and arrives after it is not shown; the model reads the list again when the change is stored.
- `AppLinkActions` (OpenTodoDesignSystem): the environment value that notes, comments and the origin use. Without it, app links are text.
- `View.opensAppLinks(_:)` (App/Shared/AppLinks): sets that value on a task's detail and shows the confirmation.

Displayed text never carries an app's real address as its link. It carries `opentodo-app-link:…` (`AppLink.inAppURL`), which only Dayline can read back, so a context menu or a drag cannot go around the confirmation. **Copy Link** in a system menu therefore copies that form; the confirmation shows the address as selectable text.

## Encrypted accounts

An end-to-end encrypted account sends the entire JSON string as encrypted content. An unlocked client can edit the list. **Don't ask again** stays on this device for this account, even when the list syncs to another device.

## Tests

The UI tests cover iPhone (`SettingsTests`), iPad Pro and mini (`PadAppLinkUITests`) and Mac (`MacAppLinkUITests`). They check the whole address, including the query and fragment, then turn on **Don't ask again** and cancel. Opening the link a second time must still ask. These tests never launch an external app.

The package suites include `AppLinksTests`, `TaskOriginTests`, `NotesMarkdownTests`, `CommentLinkTests`, `LiveAppLinksTests`, `AppLinksModelTests` and `WorkspaceSwitcherTests`. `AppLinksTests` reads upstream's shared examples from a local copy.

```sh
DAYLINE_APP_LINK_VECTORS=/path/to/app_links.vectors.json swift test --filter AppLinksTests
```

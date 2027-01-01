# dayline-todo.app

The site is plain HTML, CSS and JavaScript with no build step or external resources. Cloudflare serves each page at its extensionless URL. Keep the existing support, privacy, imprint, press, roadmap and release links stable.

- `index.html` includes the sunrise illustration and real device screens. `home.js` runs the short entrance, replay control, sample Quick Add and device selector. Reduce Motion stops active animations and disables pointer movement. The sample tasks are local examples.
- `start.html` covers the Mac download and the TestFlight beta. Link to `/start#mac` for installation, `/start#demo` for temporary sample tasks or `/start#server` to connect OpenTodo. The server token and any additional Cloudflare Access sign-in are separate.
- The homepage and repository README point to `/start#mac`. Update the DMG and checksum links, version and file size in `start.html` on each Mac release. Check the App Store version separately. Keep Homebrew under **Next** until the public cask has passed an installation and upgrade check.
- `/#preview` and the repository README share the six `img/app/preview-*.webp` files. They show the 1.1 development build, separate from the 1.0.0 downloads. Capture the Today timeline, the Ramble review sheet and the account menu on an iPhone 17 simulator in English, light and dark. Use `--fixtures`, `-OpenTodoTodayLayout timeline` for Today and `--switching-fixture --two-workspaces` for the account menu. Capture fictional tasks with XCUITest and export the original PNGs from the test result. Convert each with `cwebp -m 6 -q 87 -resize 720 0`, check both themes at full size and retain the section links when the preview changes.
- Other `img/app/*.webp` files: made with `scripts/ci/designlab-screenshots.sh` (iPhone, English), then `sips -Z 1300` and `cwebp -q 72`. The Watch shot (`watch-today.webp`) is `xcrun simctl io <watch simulator> screenshot` of the Watch app launched with `--prototype --simulate-instant-sync`; watchOS has no status bar override, so the clock shows the time it was taken. The Mac shots (`mac-*.webp`) are single-window captures (`screencapture -o -l <window id>`, then `sips -Z 1600`); never use a full-screen capture, it shows whatever else is on the desktop. Re-run them when the app's look changes.
- `main.js` enhances navigation, language and section links, and release search. It follows the system appearance and keeps manual overrides for the current tab in session storage. Essential information remains readable with JavaScript off.
- `style.css` holds the shared layout, themes, breakpoints and motion preferences. Shared SVG symbols live in `img/icons.svg`.
- `changelog.html`: "What's new", linked from the header. Entries go between `<!-- changelog:start -->` and `<!-- changelog:end -->`, newest first; the comment there describes the markup. They are written by `scripts/release/changelog.py` when a `v*` tag is pushed, from the `## Changelog` lines of the merged pull requests, and arrive as a pull request "Changelog for v…" to polish and merge. `/changelog` serves `changelog.html`, as `/support` serves `support.html` (see "Hosting"). Where the words come from and how to fix one: [docs/release.md](../docs/release.md), "Changelog". Builds without a tag get their entry from `scripts/release/post-build.sh` ("Builds without a tag" there).
- `roadmap.html` (`/roadmap`, linked from every header and footer): the public roadmap, Now / Next / Later. It is **generated** from [docs/roadmap.md](../docs/roadmap.md) by `scripts/release/roadmap.py`; never edit it by hand. Change the Markdown, run `python3 scripts/release/roadmap.py` and commit both files (a test fails while they differ). Its header and footer live in that script: when the navigation of the other pages changes, change it there too. How to update it: [docs/release.md](../docs/release.md), "Roadmap".
- The header links Features, What’s new, Roadmap, Support and Get Dayline. The footer includes feedback and legal links. Keep language fragments such as `/support#feedback-de`, `/privacy#de` and `/imprint#en` working.
- Feedback opens the bug and feature forms in this repository. The roadmap links to the same issue list. Check both the English and German links in `support.html` whenever an issue template changes. Keep security reports private.
- `changelog.xml`: the Atom feed of the changelog, linked from `changelog.html`'s `<head>` and listed in `sitemap.xml`. `changelog.py` writes it again with every entry; after editing `changelog.html` by hand, run `python3 scripts/release/changelog.py feed` (a test fails when the two differ).
- The homepage and setup page link to the public TestFlight invitation. The walkthrough opens on YouTube. Keep videos and analytics off the page itself.
- `press.html` (`/press`, linked from every footer): the press kit. Fact sheet, texts in English and German, app icons, screenshots, social images, name and colours, the OpenTodo note. Its files are in `press/`:
  - `press/icons/`: the 1024 px app icons from `docs/images/app-icon/` (transparent, corners applied) and the Watch icon.
  - `press/social/`: social images in 1200×630, 1080×1080, 1080×1350, 1080×1920 and 1500×500, light and dark. Rendered from HTML with Playwright from the full-size screenshots; render them again when the app's look changes.
  - `press/thumbs/`: small WebP previews for the page only.
  - `press/dayline-press-kit.zip`: everything above plus the full-size screenshots (iPhone English light and dark, German light; Mac light and dark; Watch) and `Dayline-facts.txt`. Rebuild it when any of these change, and update the size on the download button.
- `img/og.jpg`: the 1200×630 link preview (`og:image`, `twitter:card`). It is rendered from HTML with Playwright using `img/app/today-light.webp` and `watch-today.webp`; render it again when those change.
- The homepage carries a JSON-LD `SoftwareApplication` block (free, English and German). Keep its languages in step with the released app.
- Credit OpenTodo on the homepage and in every footer. Do not use the OpenTodo logo.

## Hosting: Cloudflare Workers (static assets)

The site is a Worker with static assets only, configured in [`wrangler.jsonc`](../wrangler.jsonc) at the repository root: it serves `website/`, answers unknown paths with `404.html`, and serves `support.html` at `/support`, `privacy.html` at `/privacy`, `changelog.html` at `/changelog` and `roadmap.html` at `/roadmap` (`html_handling: auto-trailing-slash`; the first two are the URLs to enter in App Store Connect). `_headers` sets the security headers; `.assetsignore` keeps this README off the site.

One-time setup, in the Cloudflare dashboard:

1. **Register the domain:** Domain Registration › Register Domains › `dayline-todo.app`.
2. **Create the Worker:** Workers & Pages › Create application › Import a repository › this repository.
   - Project name: `dayline-todo` (must match `name` in `wrangler.jsonc`)
   - Build command: *(empty)*
   - Deploy command: `npx wrangler deploy`
   - Non-production branch deploy command: `npx wrangler versions upload` (the default)
   - Root directory: the repository root (the default)
3. **Attach the domain:** the Worker › Settings › Domains & Routes › Add › Custom domain › `dayline-todo.app` (and `www.dayline-todo.app` if wanted).

Configure the production branch as `main` and watch `website/*`. Deploy reviewed changes from that branch. Keep preview builds disabled for untrusted branches. `.app` domains are HTTPS-only in every browser; Cloudflare issues the certificate automatically.

Check the configuration without an account: `npx wrangler deploy --dry-run` from the repository root.

## Editing

- Keep the privacy policy in step with the app: if the app starts sending anything new (push tokens, crash reports), update `privacy.html` in both languages, and the App Privacy answers in [docs/release.md](../docs/release.md), before that version ships.
- Icons in `img/` are resized from `docs/images/app-icon/icon-default-1024.png`.
- Test locally with `npx wrangler dev --local` from the repository root. Check the extensionless paths, an unknown path, the navigation menu at phone widths, both themes, Reduce Motion, and the start, roadmap and release fragments. Run the roadmap and changelog tests under `scripts/release/` before publishing.

<div align="center">

<img src="docs/assets/dayline-icon.png" width="96" height="96" alt="">

# Dayline for OpenTodo

**Plan your day on iPhone, iPad, Mac and Apple Watch.**<br>
Keep your tasks on your own [OpenTodo](https://open-todo.app/) server and work offline.

[![Download on the App Store](https://img.shields.io/badge/App_Store-Download-5052D6?style=for-the-badge&logo=apple&logoColor=white)](https://apps.apple.com/us/app/dayline-for-opentodo/id6844406491)
[![Download for Mac](https://img.shields.io/badge/macOS-Download-24292f?style=for-the-badge&logo=apple&logoColor=white)](https://dayline-todo.app/start#mac)
[![GitHub Sponsors](https://img.shields.io/badge/GitHub_Sponsors-24292f?style=for-the-badge&logo=githubsponsors&logoColor=ea4aaa)](https://github.com/sponsors/Olli0103)
[![Buy Me a Coffee](https://img.shields.io/badge/Buy_Me_a_Coffee-ffdd00?style=for-the-badge&logo=buymeacoffee&logoColor=111111)](https://buymeacoffee.com/dayline)

Maintained by [@Olli0103](https://github.com/Olli0103) · [MIT licence](LICENSE)

[Website](https://dayline-todo.app) · [What's new](https://dayline-todo.app/changelog) · [Preview 1.1](#a-first-look-at-dayline-11) · [Build from source](#build-from-source) · [User guide](docs/help/README.md) · [Community](https://github.com/OpenTodoApp/dayline-todo/discussions) · [Get help](https://dayline-todo.app/support)

<a href="https://youtu.be/2rUNgeuRSZE">
  <img src="https://i.ytimg.com/vi/2rUNgeuRSZE/maxresdefault.jpg" width="800" alt="Watch the Dayline walkthrough for iPhone, Mac and Apple Watch on YouTube">
</a>

**[▶ Watch the walkthrough on YouTube](https://youtu.be/2rUNgeuRSZE)**

</div>

## Try Dayline

[Dayline 1.0.0](https://dayline-todo.app/changelog#v1-0-0) is free and available in English and German. You don't need a Dayline account.

1. [Get Dayline on the App Store](https://apps.apple.com/us/app/dayline-for-opentodo/id6844406491) for iPhone, iPad and Apple Watch, or [download the native Mac app](https://dayline-todo.app/start#mac).
2. Choose **demo data** to explore the app, or enter your OpenTodo server address.
3. For your own tasks, create an API token in OpenTodo under **Settings → Integrations → API tokens** and sign in.

**On Mac**, download the DMG for Apple silicon or Intel and drag Dayline to Applications. [Homebrew support is planned](https://dayline-todo.app/roadmap#next).

**Using end-to-end encryption?** With Dayline 1.0, use the OpenTodo web app for encrypted personal tasks.

## A first look at Dayline 1.1

**In development.** These screenshots show the next version with sample data. [Explore the preview](https://dayline-todo.app/#preview) or join the optional [TestFlight beta](https://testflight.apple.com/join/XfPDGUBB) to try upcoming builds.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="website/img/app/preview-timeline-dark.webp">
    <img src="website/img/app/preview-timeline-light.webp" width="30%" alt="Today with tasks placed on an hourly timeline">
  </picture>
  &nbsp;
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="website/img/app/preview-ramble-dark.webp">
    <img src="website/img/app/preview-ramble-light.webp" width="30%" alt="Ramble turning one note into three tasks for review">
  </picture>
  &nbsp;
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="website/img/app/preview-accounts-dark.webp">
    <img src="website/img/app/preview-accounts-light.webp" width="30%" alt="Switching between OpenTodo servers and workspaces on iPhone">
  </picture>
</p>

- **Timeline.** Find a gap in Today, drag a task into it and adjust how long it takes.
- **Ramble.** Speak or type a note, review the suggested tasks and save the ones you want.
- **Multiple servers.** Switch between work and home without signing out. Pin projects from both servers together.

The development build supports [16 languages](docs/localization.md). You can unlock an existing end-to-end encrypted account on your device with your passphrase or recovery key. Shared projects remain in plain text. [What leaves your device](Packages/OpenTodoKit/Sources/OpenTodoFeatures/Help/Guide/en/privacy.md)

## From Inbox to Today

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/screens/iphone-today-dark.webp">
    <img src="docs/assets/screens/iphone-today-light.webp" width="29%" alt="Today on iPhone with overdue tasks at the top">
  </picture>
  &nbsp;
  <img src="docs/assets/screens/iphone-quickadd-dark.webp" width="29%" alt="Quick Add highlighting a recognised date, priority and project">
  &nbsp;
  <img src="docs/assets/screens/iphone-upcoming-light.webp" width="29%" alt="Upcoming with a week of dates and planned tasks">
</p>

- **Capture a task.** Type `Call the plumber tomorrow at 9 p1 #Home` in Quick Add. Review the date, priority and project before saving. Offline, Dayline still recognises dates, times and priorities.
- **Plan the week.** Open Today for overdue and due tasks. In Upcoming, pick a date, a part of the day or Someday. Add notes, labels, deadlines and subtasks as you go.
- **Act on a reminder.** Complete a task from a notification or the Today widget. On iPhone, set a reminder for when you arrive or leave. Undo an accidental edit, completion or deletion.

## At your desk and on your wrist

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/screens/mac-upcoming-dark.webp">
    <img src="docs/assets/screens/mac-today-light.webp" width="69%" alt="Dayline on the Mac with the sidebar, task list and inspector">
  </picture>
  &nbsp;
  <img src="docs/assets/screens/watch-today.webp" width="22%" alt="The Today list on Apple Watch">
</p>

**On iPad**, the sidebar, the list and the open task stand side by side, with keyboard shortcuts, pointer support and several windows. **On Mac**, bring up Quick Entry over another app, then use the keyboard to organise tasks in the sidebar, list and inspector. **On Apple Watch**, dictate a task into the Inbox or check off an item in Today. The Watch keeps your changes until the paired iPhone confirms them.

Dayline also supports Siri, Shortcuts, Spotlight, the Share sheet and Control Center. The interface supports Dynamic Type, VoiceOver and Reduce Motion. All screenshots use fictional tasks.

## Requirements

| Device | Minimum version |
| --- | --- |
| iPhone | iOS 26 |
| iPad | iPadOS 26 |
| Mac | macOS 26 |
| Apple Watch | watchOS 26 and an iPhone running Dayline |

For sync, use an [OpenTodo](https://open-todo.app/) server you own or have access to. Dayline has been tested with OpenTodo v1.15 and [local servers running 1.6.0, 1.14.0 and 1.25.1](docs/1.1-verification.md). It supports [Cloudflare Tunnel and Access](docs/cloudflare.md).

## Privacy and sync

Dayline stores a working copy in SQLite. You can read, add, edit and complete tasks without a connection. Changes queue on the device until it reconnects to your server through the [OpenTodo sync protocol](https://open-todo.app/developers/docs/sync/).

The app has no analytics, advertising or third-party crash reporting. Read the [privacy policy](https://dayline-todo.app/privacy) or [report a security issue privately](SECURITY.md).

## Build from source

Use a Mac with Xcode 27.2 (minimum 27.1) and Swift 6. Clone this repository and run the following in its root directory.

```sh
cp -n Config/Example.xcconfig Config/Local.xcconfig
open OpenTodo.xcodeproj
```

The example configuration is enough for simulator builds. For a physical device, set your own signing team and bundle prefix in the local file. Keep that file out of Git.

Select the **OpenTodo** scheme for an iPhone or iPad simulator or **My Mac**, or **OpenTodoWatch** for a Watch simulator. You can also build from the command line.

```sh
xcodebuild -project OpenTodo.xcodeproj -scheme OpenTodo -destination 'generic/platform=iOS Simulator' build
```

The package tests also run on Linux with Swift 6.

```sh
swift test --package-path Packages/OpenTodoKit --force-resolved-versions
```

The Xcode project, targets and Swift modules keep the name **OpenTodo** (`OpenTodo` scheme, `OpenTodoKit` package). `OpenTodo.xcodeproj` is generated by [XcodeGen](https://github.com/yonaskolb/XcodeGen) from `project.yml` and committed, so a clean clone builds without extra tools. Only when targets, build settings or package products change, edit `project.yml`, run `xcodegen generate`, and commit both.

## Architecture

Dayline uses SwiftUI and a shared [Swift package](Packages/OpenTodoKit). The Xcode project contains the universal iPhone and iPad app, the Mac app, extensions and companion Watch app.

<details>
<summary>Explore the Swift modules</summary>

| Module | What it does |
|---|---|
| `OpenTodoModel` | Value types and the pure list rules (Today, Upcoming, counts, day start) |
| `OpenTodoFixtures` | Sample tasks and accounts for demos and tests |
| `OpenTodoAPI` | REST client for the OpenTodo API, with the error taxonomy |
| `OpenTodoCredentials` | Keychain storage for tokens and accounts |
| `OpenTodoPersistence` | Local SQLite store, migrations, observable queries |
| `OpenTodoSync` | The OpenTodo sync protocol: pull, push, outbox |
| `OpenTodoRepository` | The single interface the UI talks to |
| `OpenTodoFeatures` | View models shared by iPhone, iPad, Mac and Watch |
| `OpenTodoDesignSystem` | Colours, rows, chips and status surfaces |
| `OpenTodoWatchBridge` | Messages between iPhone and Watch |
| `OpenTodoExtensionBridge` | Data shared with widgets and extensions |

</details>

| For | Start here |
| --- | --- |
| Product and design | [Roadmap](docs/roadmap.md) · [Design brief](docs/design.md) · [User experience](docs/ux-concept.md) |
| Engineering | [Architecture](docs/architecture.md) · [Server contract](docs/server-contract.md) · [Website](website/README.md) |
| Contributors | [Workflow](docs/workflow.md) · [Releases](docs/release.md) · [Code of Conduct](CODE_OF_CONDUCT.md) |

## Contributing

[Report a bug](https://github.com/OpenTodoApp/dayline-todo/issues/new?template=bug_report.yml), [request a feature](https://github.com/OpenTodoApp/dayline-todo/issues/new?template=feature_request.yml), help with translations or open a pull request. Read [Contributing](CONTRIBUTING.md) first. Use fictional data in examples, screenshots and tests.

[How we work](docs/workflow.md) · [Plan for version 1](docs/v1-plan.md) · [Meet the contributors](https://github.com/OpenTodoApp/dayline-todo/graphs/contributors)

## Support the project

If Dayline helps you, share it with another OpenTodo user or support development through [GitHub Sponsors](https://github.com/sponsors/Olli0103) or [Buy Me a Coffee](https://buymeacoffee.com/dayline).

## Built on OpenTodo

Dayline wouldn't exist without [OpenTodo](https://open-todo.app/), the free, open-source task manager you host yourself, made by the OpenTodo contributors ([OpenTodo on GitHub](https://github.com/OpenTodoApp/OpenTodo)). Its server keeps your tasks, its sync protocol keeps your devices in step, and its documentation is what Dayline is built from. Thank you to everyone who builds OpenTodo.

Dayline is maintained separately from the OpenTodo server. Apple, iPhone, iPad, Mac and Apple Watch are trademarks of Apple Inc.

## Star History

<a href="https://www.star-history.com/?repos=OpenTodoApp%2Fdayline-todo&type=date&legend=top-left">
 <picture>
   <source media="(prefers-color-scheme: dark)" srcset="https://api.star-history.com/chart?repos=OpenTodoApp/dayline-todo&type=date&theme=dark&legend=top-left" />
   <source media="(prefers-color-scheme: light)" srcset="https://api.star-history.com/chart?repos=OpenTodoApp/dayline-todo&type=date&legend=top-left" />
   <img alt="Star History Chart" src="https://api.star-history.com/chart?repos=OpenTodoApp/dayline-todo&type=date&legend=top-left" />
 </picture>
</a>

## License

MIT. See [LICENSE](LICENSE).

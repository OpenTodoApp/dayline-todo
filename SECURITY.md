# Security policy

## Reporting a vulnerability

Please report security problems **privately**, not in a public issue, discussion or pull request.

Open the **Security** tab and choose **Report a vulnerability**. If the button is unavailable, use the private contact on the [Dayline support page](https://dayline-todo.app/support) to ask for a secure reporting channel. Keep technical details private until you have one.

In your report, describe what you found, how to reproduce it, the app build, the device and the system version.

**Never include real credentials or server details**, not even in a private report: no access tokens, passwords, Cloudflare Access tokens or `CF_Authorization` cookies, and no hostnames or addresses of real servers. Use `example.com` and made-up values; if a real value is the only way to show the problem, say so and we will agree on a safe way.

We will confirm the report, keep you informed while we work on a fix, and credit you once it is fixed, if you wish.

## Supported versions

Please report issues with the current App Store release or the latest TestFlight build. Include which one you used. Older builds are not patched.

## Scope

In scope: the Dayline apps for iPhone, Mac and Apple Watch and the code in this repository, for example how the app stores credentials in the Keychain, talks to the server, handles Cloudflare Access, or shares data with the Watch and Spotlight.

Out of scope: the OpenTodo server itself. Report problems in the server to the [OpenTodo project](https://open-todo.app/). Problems with Cloudflare or Apple services go to those vendors.

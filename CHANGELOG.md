# Changelog
All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [v0.3.2-2] - 2026-12-29
### :construction_worker: Build System
- [`f60745c`](https://github.com/visibilityspots/dockerfile-paperclip-runner/commit/f60745cffe20b0efbc8c89eeaa4ec5481a0620ac) - **deps**: bump node from 26.15.0-trixie-slim to 26.15.1-trixie-slim *(PR [#8](https://github.com/visibilityspots/dockerfile-paperclip-runner/pull/8) by [@dependabot[bot]](https://github.com/apps/dependabot))*


## [v0.3.2-1] - 2026-12-22
### :construction_worker: Build System
- [`85cdf2d`](https://github.com/visibilityspots/dockerfile-paperclip-runner/commit/85cdf2d98846618deae60d3c7e5e59ee397694de) - **deps**: bump node from 24.24.0-trixie-slim to 26.15.0-trixie-slim *(PR [#2](https://github.com/visibilityspots/dockerfile-paperclip-runner/pull/2) by [@dependabot[bot]](https://github.com/apps/dependabot))*
- [`3988c9e`](https://github.com/visibilityspots/dockerfile-paperclip-runner/commit/3988c9ef10ba3fd45431443806cc5a86933e79e2) - tag and release a merged agent or dependabot PR automatically *(PR [#7](https://github.com/visibilityspots/dockerfile-paperclip-runner/pull/7) by [@visibilityspots](https://github.com/visibilityspots))*


## [v0.3.1] - 2026-12-19
### :bug: Bug Fixes
- [`f982a30`](https://github.com/visibilityspots/dockerfile-paperclip-runner/commit/f982a30f4af6b7dcc60cdb3b4e8e7705c05d7bda) - **entrypoint**: fail closed on an unreadable mount table, tidy lockdown docs *(PR [#5](https://github.com/visibilityspots/dockerfile-paperclip-runner/pull/5) by [@visibilityspots](https://github.com/visibilityspots))*
- [`d2019c9`](https://github.com/visibilityspots/dockerfile-paperclip-runner/commit/d2019c974e16185b794ebcb2e7f3626b9251ddf6) - **docker**: remove npm after installing claude code *(PR [#6](https://github.com/visibilityspots/dockerfile-paperclip-runner/pull/6) by [@visibilityspots](https://github.com/visibilityspots))*


## [v0.3.0] - 2026-12-18
### :sparkles: New Features
- [`b3cf5e5`](https://github.com/visibilityspots/dockerfile-paperclip-runner/commit/b3cf5e53b5f99cd442c0885f6e8dd20078eac6d9) - **entrypoint**: lock down /secrets and /local before sshd starts *(PR [#4](https://github.com/visibilityspots/dockerfile-paperclip-runner/pull/4) by [@visibilityspots](https://github.com/visibilityspots))*


## [v0.2.0] - 2026-12-16
### :construction_worker: Build System
- [`1586b51`](https://github.com/visibilityspots/dockerfile-paperclip-runner/commit/1586b517a640477097cd5d1ba8fef33c0cca373e) - build multi-arch (amd64, arm64) and run e2e on both *(PR [#3](https://github.com/visibilityspots/dockerfile-paperclip-runner/pull/3) by [@visibilityspots](https://github.com/visibilityspots))*


## [v0.1.0] - 2026-12-15
### :sparkles: New Features
- [`6e67b30`](https://github.com/visibilityspots/dockerfile-paperclip-runner/commit/6e67b30efdaafdde73dfefaa2e068bc8c1cbc9c4) - add the paperclip runner image *(PR [#1](https://github.com/visibilityspots/dockerfile-paperclip-runner/pull/1) by [@visibilityspots](https://github.com/visibilityspots))*

### :construction_worker: Build System
- [`5e20f60`](https://github.com/visibilityspots/dockerfile-paperclip-runner/commit/5e20f6075596af812eccc038c33a8f0c6ac0206f) - add the build, e2e, trivy and Docker Hub description workflows *(commit by [@visibilityspots](https://github.com/visibilityspots))*

[v0.1.0]: https://github.com/visibilityspots/dockerfile-paperclip-runner/compare/44f945944d51f6a53878d75b0cf0355b481fb7fc...v0.1.0
[v0.2.0]: https://github.com/visibilityspots/dockerfile-paperclip-runner/compare/v0.1.0...v0.2.0
[v0.3.0]: https://github.com/visibilityspots/dockerfile-paperclip-runner/compare/v0.2.0...v0.3.0
[v0.3.1]: https://github.com/visibilityspots/dockerfile-paperclip-runner/compare/v0.3.0...v0.3.1
[v0.3.2-1]: https://github.com/visibilityspots/dockerfile-paperclip-runner/compare/v0.3.1...v0.3.2-1
[v0.3.2-2]: https://github.com/visibilityspots/dockerfile-paperclip-runner/compare/v0.3.2-1...v0.3.2-2

# Security Policy

## Reporting a Vulnerability

Please **do not** report security vulnerabilities through public GitHub issues,
pull requests, or discussions.

Instead, report them privately through GitHub's
[private vulnerability reporting](https://github.com/siftech/cheri-pit/security/advisories/new)
("Security" tab → "Report a vulnerability").

Please include:

- A description of the issue and its potential impact
- The affected file(s), port(s), or component (plugin, guide, infra, scripts)
- Steps to reproduce, or a proof of concept if available

We will acknowledge your report, investigate, and keep you informed of our progress.

## Scope

- **In scope:** the cheri-pit plugin, the infrastructure under `infra/`, the scripts
  under `scripts/`, and the port recipes under `projects/`.
- **Upstream projects:** vulnerabilities in a ported third-party project that are not
  introduced by a cheri-pit patch should be reported to that project's maintainers.
  If the issue is introduced or made worse by a `cherilinux.patch`, report it here.

## Supported Versions

Only the latest release on the default branch receives security fixes.

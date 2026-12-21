# Security Policy

## Supported Versions

AcidScope is currently in early development. Security fixes are applied to the latest commit on the `main` branch and the most recent release (once releases are published).

| Version | Supported |
| ------- | --------- |
| `main` (development) | :white_check_mark: |

## Reporting a Vulnerability

Please **do not** report security vulnerabilities through public GitHub issues, discussions, or pull requests.

Instead, report them privately using one of the following methods:

1. **GitHub Private Vulnerability Reporting** *(preferred)*:  
   Go to the **Security** tab of this repository and click **Report a vulnerability**:  
   https://github.com/DPattee/AcidScope/security/advisories/new
2. **Direct contact**: `security@acidscope.com`

Please include as much detail as possible to help reproduce and assess the issue:

- Type of vulnerability (e.g., crash/memory corruption in native code, privilege escalation, malformed `.milk` preset handling, NDI/network issue)
- Affected component (`AcidScopeMac`, `AcidScopeMacWidget`, `AcidScopeiOS`, `AcidScopeCore`, `AcidScopeProtocol`, or third-party dependency)
- Steps to reproduce or a minimal proof of concept
- macOS / iOS version and hardware architecture (Apple Silicon / Intel)

## Response Timeline

We aim to acknowledge new reports within **5 business days** and provide status updates as the issue is investigated and resolved.

Once a fix is available, we will coordinate disclosure and credit reporters who wish to be acknowledged.

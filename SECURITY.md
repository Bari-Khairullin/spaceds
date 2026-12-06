# Security Policy

## Reporting a vulnerability

Please report security issues privately through GitHub Security Advisories:
open the **Security** tab of this repository and choose **Report a vulnerability**.
Do not open a public issue for a vulnerability.

## API keys

SpaceDS stores the DeepSeek API key in plain text on your Mac:

- `api-key.txt` when the app runs from a source checkout
- `~/Library/Application Support/SpaceDS/api-key.txt` for an installed build

`api-key.txt` is excluded from version control. Never commit it and never attach
it to an issue. If a key is exposed, revoke it in the
[DeepSeek platform](https://platform.deepseek.com/api_keys) and create a new one.

## Scope

The most useful reports are issues that can leak chat history, local files, the
API key, or allow code execution outside the workspace folder.

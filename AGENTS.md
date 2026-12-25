# Agent Instructions

When creating issues, Pull Requests, or commits, please adhere to the following conventions:

## Semantic Prefixes
All issues, PR titles, and commit messages must start with one of the following semantic prefixes:
- `feat`: A new feature
- `fix`: A bug fix
- `docs`: Documentation only changes
- `style`: Changes that do not affect the meaning of the code (whitespace, formatting, missing semi-colons, etc)
- `refactor`: A code change that neither fixes a bug nor adds a feature
- `perf`: A code change that improves performance
- `test`: Adding missing tests or correcting existing tests
- `build`: Changes that affect the build system or external dependencies (example scopes: gulp, broccoli, npm)
- `ci`: Changes to our CI configuration files and scripts (example scopes: Travis, Circle, BrowserStack, SauceLabs)
- `chore`: Other changes that don't modify src or test files
- `revert`: Reverts a previous commit

## Capitalization
- Do NOT use Title Case (Capitalizing Every Word).
- Use sentence case for the description following the prefix.

**Examples:**
- ✅ `feat: add new search functionality`
- ❌ `Feat: Add New Search Functionality`
- ❌ `Add new search functionality`
 
## PR Template
- Ensure you use the provided Pull Request template when creating a PR.
- Fill out all relevant sections (Summary, Type of Change, Checklist).
- When using the command line, verify the PR description is correctly formatted.

## License Compliance
Mneme is distributed under `Apache-2.0` and must stay compatible with both `Apache-2.0` and iOS App Store / Google Play distribution.

- **Code dependencies & submodules:** Allow only permissive licenses (`MIT`, `BSD-2-Clause`, `BSD-3-Clause`, `Apache-2.0`, `ISC`, `Zlib`, `Unlicense`, `CC0-1.0`). Forbidden: `GPL`, `AGPL`, `CC-BY-SA`, non-commercial (`NC`), and un-audited weak copyleft (`LGPL`, `MPL-2.0`) outside explicit Linux-only exceptions (currently `dbus` and `nm` under `MPL-2.0`, never linked into mobile/web builds).
- **ML models & corpora:** Allow only `MIT`, `Apache-2.0`, `BSD-2-Clause`, `BSD-3-Clause`, `OpenMDW-1.1`, `CC0-1.0`, `CC-BY-4.0`, or public domain. Always verify the primary upstream license (never ship models with empty or ambiguous `LICENSE` files). Keep `docs/model-lock.json`, `docs/licenses/`, and `MODEL_LICENSES` / `silero_vad.LICENSE` in `tool/sync_r2_assets.sh` in sync.
- **Automated check (mandatory):** Run `python3 tool/check_licenses.py` (also enforced in CI by `.github/workflows/main.yaml`) before committing or opening a PR whenever dependencies, submodules, models, or license files change.


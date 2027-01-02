# QSL Manager mobile + web update

This source package contains the cumulative mobile and server/web changes from the preceding EYEBALL/notebook update plus this QSL inventory update.

## Current changes

- QSL number reallocation on mobile and web. A whole card can receive a new ID while preserving its direction, linked logs, status and processed timestamp. Selected orphaned logs whose ADIF QSL flag is set but whose card/link is missing can also be reallocated from Log Management.
- Mobile normal card generation now allows either a pending inventory state or direct completed outbound/inbound state, with processing time recorded immediately. Directly completed cards do not need a later scan.
- Web Card Management supports selecting multiple cards and batch processing. A batch must have one direction; pending cards are processed at the current UTC time; already-completed cards of that direction are skipped. A confirmation dialog is shown before applying the batch.
- Includes the prior mobile EYEBALL log-entry and notebook feature, plus notes sync and Pack support.

## Server verification performed

- `node --check server/routes/qsl.js`
- `node --check src/api/qsl.js`
- TypeScript `transpileModule` JSX syntax parse for `CardManagement.jsx` and `LogManagement.jsx`
- `node --test test/*.test.js`: 28 tests passed.
- `git diff --check`: passed for both repositories.

The test environment did not contain Flutter/Dart or server `node_modules`. Therefore Flutter analysis/build and a full Vite production build were not run. Install dependencies and run the platform commands in the project roots before deployment.

## Git

The mobile app and web/server are separate repositories. See the final response for complete PowerShell commit commands. Apply the matching patch from each repository root if using patch-based integration.

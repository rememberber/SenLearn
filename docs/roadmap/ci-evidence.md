# CI evidence and timing

The ordinary Apple Silicon iPhone and iPad simulator jobs each build the test
bundles once, execute the real unit tests without rebuilding, reset only their
own disposable simulator, and execute the real UI tests without rebuilding.
The simulator checks are not physical-device measurements.

A successful job now requires both actual xcresult summaries and the test-case
trees from Apple's xcresulttool to match all XCTest declarations in the checkout
(no missing, duplicate, skipped, expected-failure, failed or wrong-target test).
It also verifies the chosen simulator's name, actual device ID, ARM architecture,
OS build, execution order, exact source SHA and Xcode version. At the P0 baseline
this means 53 unit and 6 UI test cases on each actual simulator, not a mocked
test result or a substitute smoke check.

Successful CI publishes two independently downloadable artifacts: the compact
JSON result summary and the PNG screenshot evidence plus Apple's attachment
manifest. The summary references and hashes the real required screenshots.
Every explicitly requested UI screenshot must exist; P0 captures 13 per device.
The full original unit and UI xcresult directories are retained on any failure,
and can be requested for a successful spot check with the workflow dispatch
Boolean `full_evidence`. The report and images never require a full xcresult
download to the developer's computer during normal acceptance.

Historical measurement (run 52741247096, before the newer split-test workflow):
ARM iPhone spent 820 seconds on compile and actual tests out of 869 seconds
overall; upload was only 6 seconds. The older full iPhone result is 98 MiB,
whereas its separately exported 12 actual screenshots from the failed historical
run plus manifest occupy 5.9 MiB. The missing 13th screenshot is correctly
rejected by the new validator, as is the failing historical UI test. The already
approved ARM-only matrix removes the older Intel simulator bottleneck; hosted
ARM queue time and real speech/UI execution still dominate. Do not skip actual
tests or merge distinct iPhone/iPad acceptance for speed. Reassess compile vs
execution timings after a successful split-test run: sharing a large test bundle
across runners could add more upload/download and queue time than it saves.

## 2.0.0-dev.4

No changes. Released together with `flutter_api_client` 2.0.0-dev.4.

## 2.0.0-dev.3

No changes. Released together with `flutter_api_client` 2.0.0-dev.3.

## 2.0.0-dev.2

Pre-release, for `flutter_api_client` 2.0.0-dev.2. Opt in with
`flutter_api_client_generator: ^2.0.0-dev.2`.

* First release. The `api_spec_builder` and `api_spec_test_builder` builders
  move here from `flutter_api_client` 2.0.0-dev.1, unchanged in what they
  generate. They now apply automatically (`auto_apply: dependents`), so no
  `build.yaml` is needed; their keys are
  `flutter_api_client_generator|api_spec_builder` and
  `flutter_api_client_generator|api_spec_test_builder`.

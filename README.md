[![Actions Status Alpha](https://github.com/defold/extension-iap/actions/workflows/bob.yml/badge.svg)](https://github.com/defold/extension-iap/actions)

# In-app purchase extension for Defold

Defold [native extension](https://www.defold.com/manuals/extensions/) which provides access to In-app purchase functionality on iOS, Android (Google Play and Amazon) and Facebook Canvas platforms.

[Manual, API and setup instructions](https://www.defold.com/extension-iap/) is available on the official Defold site.

## Restore callback tests

The iOS and Google Play bindings share request tracking and Lua completion handling in [iap_private.cpp](extension-iap/src/iap_private.cpp). On macOS with Xcode and a local Defold engine build, run both bindings against simulated store responses.

```sh
DYNAMO_HOME=/path/to/defold/tmp/dynamo_home ./tests/run_restore.sh
```

The tests use Defold's Lua runtime and check Amazon's listener-only behavior. Invalid script contexts and throwing listeners deliberately log errors. Both suites print `PASS` on success. Use sandbox accounts on devices to verify store authentication, cancellation, and real purchase history.

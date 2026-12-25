# ttrek-web-cdn

Declare exact browser files under the owning application's `public/` directory in `app.json`.

```json
{"cdn":{"files":["public/style.css","public/logo.svg","public/app.js"]}}
```

Package authors list paths below `assets/`. The installed component package uses `{"cdn":{"catalog":"components"}}` to enumerate its completed browser build. Paths use ASCII letters, numbers, underscores, hyphens, dots and directory separators. Allow up to 430 characters including the root directory. Include every sibling imported by CSS or JavaScript. Keep those references relative. Never include secrets, application source, user data or uploads. A Live file can remain in caches after an application is removed. Changing any published file requires a new package version or application run.

Apps can call `cdn get_file_url public/logo.svg` and `asset add theme /style.css`. Native and generated templates receive `ttrek_cdn`. Use `{{ ttrek_cdn['public/logo.svg'] or '/logo.svg' }}` for an application or `{{ ttrek_cdn['ttrek-web-files/assets/picker.js'] or prefix ~ '/_assets/picker.js' }}` for a mounted package.

## Host API

Require `ttrek-web-cdn 0.1.0`. Under `::ttrek::web::cdn`, `declarations $typedNode ?owner?` parses a typed `cdn` object. An absent field contributes an empty list. `validate_files $root $paths` verifies files and literal relative dependencies during build or publication. `index $pins` is a build helper for installed web runtimes with Core. It reads pinned package manifests and leaves the component catalog compact. Enumerate virtual catalog files with `::ttrek::web::components::cdn_files` during sync.

Construct a request context with `context $paths $mounts $packages ?origin? ?appPrefix?` and run rendering inside `with_context $context $script`. The app prefix comes from verified launch metadata, for example `v1/live/<project>/<run>`. Preview adds its signed token after the run. Omit the origin for offline use. The host retains all credentials and upload permissions. Pass only the current request context to a disposable rendering worker. Do not cache launch URLs across requests.

Run `make test` with Tcl 9.1 and tDOM on the package search path. To install, run `make install PREFIX=/path/to/runtime`.

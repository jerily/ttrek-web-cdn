package require Tcl 9.1

namespace eval ::ttrek::web::cdn {
    variable requests {}
    variable types {
        .css text/css .js text/javascript .mjs text/javascript .svg image/svg+xml
        .png image/png .jpg image/jpeg .jpeg image/jpeg .gif image/gif .webp image/webp
        .ico image/x-icon .woff2 font/woff2
    }
}
source [file join [file dirname [info script]] validation.tcl]

proc ::ttrek::web::cdn::mime {path} {
    variable types
    set ext [string tolower [file extension $path]]
    if {![dict exists $types $ext]} {error "Unsupported CDN file type: $path"}
    dict get $types $ext
}

proc ::ttrek::web::cdn::check_path {path root} {
    if {[string length $path] > 430 || [lindex [split $path /] 0] ne $root ||
        ![regexp {^[a-z]+/(?:[A-Za-z0-9_-][A-Za-z0-9_.-]*/)*[A-Za-z0-9_-][A-Za-z0-9_.-]*$} $path]} {
        error "Expected a relative CDN file below $root/: $path"
    }
    foreach part [split $path /] {
        if {[string length $part] > 255 || [string index $part end] eq "."} {error "Invalid CDN path: $path"}
    }
    mime $path
}

# The host supplies the owner. Never accept a package name or a callback from
# the application. This step only checks metadata, including on cold starts.
proc ::ttrek::web::cdn::declarations {node {owner app}} {
    if {$node eq {}} {return {}}
    lassign $node type fields
    if {$type ne "M" || [dict size $fields] != 1} {error "Expected a cdn object with exactly one field"}
    if {$owner eq "ttrek-web-components"} {
        if {[dict getdef $fields catalog {}] ne {S components}} {error "Expected the components CDN catalog"}
        return {}
    }
    lassign [dict getdef $fields files {}] type items
    if {$type ne "L"} {error "cdn.files must be an array"}
    set root [expr {$owner eq "app" ? "public" : "assets"}]
    set seen {}
    foreach item $items {
        lassign $item kind path
        if {$kind ne "S"} {error "Expected a string in cdn.files"}
        check_path $path $root
        set key [string tolower $path]
        if {[dict exists $seen $key]} {error "Duplicate CDN file: $path"}
        dict set seen $key $path
    }
    return [dict values $seen]
}

# Build-time only. Discover the installed manifests through Core's registration
# table, including providers with no application mount. Never scan a source tree.
proc ::ttrek::web::cdn::index {pins} {
    package require ttrek-web-core
    set packages {}
    dict for {name pin} $pins {
        if {![regexp {^ttrek-web-[a-z0-9-]+$} $name] || $name in {ttrek-web-cdn ttrek-web-core ttrek-web-host ttrek-web-adapters}} continue
        if {![regexp {^=?([0-9]+\.[0-9]+\.[0-9]+)$} $pin -> version]} {error "Expected an exact version for $name"}
        package require -exact ${name}::manifest $version
        set root [::ttrek::web::core::directory $name]
        set manifest [::ttrek::web::core::manifest $name]
        if {![dict exists $manifest cdn]} continue
        if {$name eq "ttrek-web-components"} {
            package require -exact ttrek-web-components $version
            ::ttrek::web::components::with_version $version {::ttrek::web::components::catalog}
            dict set packages $name [dict create version $version files {} catalog components]
        } else {
            set files [dict get $manifest cdn files]
            validate_files $root $files
            dict set packages $name [dict create version $version files $files]
        }
    }
    return $packages
}

# All request-specific URL data is transient. A trusted host can send this
# plain dictionary to a disposable Tcl handler process without any callbacks.
proc ::ttrek::web::cdn::context {appPaths mounts packages {origin {}} {appPrefix {}}} {
    if {$origin ne {} && ![regexp {^(?:https://[a-zA-Z0-9.-]+|http://(?:[a-zA-Z0-9-]+\.)*localhost|http://127\.0\.0\.1)(?::[0-9]{1,5})?$} $origin]} {
        error "Invalid CDN origin"
    }
    if {$appPrefix ne {} && ($origin eq {} || ![regexp {^v1/(?:live/task_[A-Za-z0-9]{27}/task_[A-Za-z0-9]{27}|preview/task_[A-Za-z0-9]{27}/task_[A-Za-z0-9]{27}/[a-zA-Z0-9_-][a-zA-Z0-9_.~-]*)$} $appPrefix])} {
        error "Invalid app CDN prefix"
    }
    set context {}
    foreach path $appPaths {
        check_path $path public
        set local [string range $path 6 end]
        set url $local
        if {$appPrefix ne {}} {set url $origin/$appPrefix/$path}
        dict set context app $path $url
        dict set context routes $local $url
    }
    if {$origin eq {}} {return $context}
    dict set mounts ttrek-web-widgets /_ttrek/widgets
    dict set mounts ttrek-web-components /_ttrek/components
    dict for {provider prefix} $mounts {
        set owner [lindex [split $provider @] 0]
        if {![dict exists $packages $owner]} continue
        set spec [dict get $packages $owner]
        set version [dict get $spec version]
        if {![regexp {^ttrek-web-[a-z0-9-]+$} $owner] || ![regexp {^[0-9]+\.[0-9]+\.[0-9]+$} $version]} {
            error "Invalid CDN package identity"
        }
        set base $origin/v1/pkg/$owner/$version
        if {$owner eq "ttrek-web-components"} {
            dict set context components $base
            continue
        }
        set local [string trimright $prefix /]
        switch -- $owner {
            ttrek-web-widgets {}
            ttrek-web-payments {append local /assets}
            default {append local /_assets}
        }
        foreach path [dict get $spec files] {
            check_path $path assets
            set route $local/[string range $path 7 end]
            set url $base/$path
            if {[dict exists $context routes $route] && [dict get $context routes $route] ne $url} {
                error "Ambiguous CDN route: $route"
            }
            dict set context routes $route $url
            dict set context package $owner/$path $url
        }
    }
    return $context
}

# Nested renders restore the previous context, including on failure. A
# suspended coroutine must not expose its signed URLs to a different request.
proc ::ttrek::web::cdn::with_context {context script} {
    variable requests
    set key [info coroutine]
    set saved [dict getdef $requests $key {}]
    dict set requests $key $context
    try {uplevel 1 $script} finally {
        if {$saved eq {}} {
            dict unset requests $key
        } else {
            dict set requests $key $saved
        }
    }
}

proc ::ttrek::web::cdn::current {} {
    variable requests
    dict getdef $requests [info coroutine] {}
}

proc ::ttrek::web::cdn::resolve {local} {
    set active [current]
    dict getdef $active routes $local $local
}

proc ::ttrek::web::cdn::file_url {path} {
    set active [current]
    if {![dict exists $active app $path]} {error "Undeclared CDN file: $path"}
    return [dict get $active app $path]
}

proc ::ttrek::web::cdn::component_root {} {
    set active [current]
    dict getdef $active components /_ttrek/components
}

# Include only registered URLs. Local fallbacks in package templates retain
# the mount's actual prefix, including layouts with multiple instances.
proc ::ttrek::web::cdn::fields {fields} {
    set active [current]
    set urls {}
    foreach kind {app package} {
        dict for {path url} [dict getdef $active $kind {}] {
            dict set urls $path [list S $url]
        }
    }
    dict set fields ttrek_cdn [list M $urls]
    dict set fields ttrek_components [list S [component_root]]
    return $fields
}

package provide ttrek-web-cdn 0.1.0

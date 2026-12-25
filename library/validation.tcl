# Inspect the actual bytes at publication or sync. Do not call this from URL
# resolution. The caller still enforces the aggregate archive size limits.
proc ::ttrek::web::cdn::read_file {root path} {
    set base [lindex [split $path /] 0]
    if {$base ni {public assets}} {error "Invalid CDN directory: $path"}
    set type [check_path $path $base]
    set file $root
    foreach part [split $path /] {
        set file [file join $file $part]
        if {[file type $file] eq "link"} {error "Linked CDN path: $path"}
    }
    if {[file type $file] ne "file" || [file size $file] > 4194304} {error "Invalid CDN file: $path"}
    set channel [open $file rb]
    try {set bytes [read $channel 4194305]} finally {close $channel}
    if {[string length $bytes] > 4194304 || ![valid_bytes $type $bytes]} {error "Invalid $type file: $path"}
    return $bytes
}

proc ::ttrek::web::cdn::valid_bytes {type bytes} {
    set length [string length $bytes]
    switch -- $type {
        text/css - text/javascript - image/svg+xml {
            if {[string first "\0" $bytes] >= 0 || [catch {encoding convertfrom -profile strict utf-8 $bytes} text]} {return 0}
            if {$type eq "image/svg+xml"} {return [static_svg $text]}
            return 1
        }
        image/png {
            return [expr {$length >= 45 &&
                [string range $bytes 0 15] eq [binary decode hex 89504e470d0a1a0a0000000d49484452] &&
                [string range $bytes end-11 end] eq [binary decode hex 0000000049454e44ae426082] &&
                [binary scan $bytes @16IuIu width height] == 2 && $width && $height}]
        }
        image/jpeg {
            return [expr {$length >= 20 && [string range $bytes 0 2] eq "\xff\xd8\xff" && [string range $bytes end-1 end] eq "\xff\xd9"}]
        }
        image/gif {
            return [expr {$length >= 14 && [string range $bytes 0 5] in {GIF87a GIF89a} && [string index $bytes end] eq ";"}]
        }
        image/webp {
            return [expr {$length >= 24 && [string range $bytes 0 3] eq "RIFF" &&
                [binary scan $bytes @4iu size] && $length == $size + 8 &&
                [string range $bytes 8 15] in {{WEBPVP8 } WEBPVP8L WEBPVP8X} &&
                ([string range $bytes 12 15] ne "VP8X" || ([binary scan $bytes @20cu flags] && !($flags & 2)))}]
        }
        image/x-icon {
            if {$length < 22 || [string range $bytes 0 3] ne "\0\0\1\0" ||
                ![binary scan $bytes @4su count] || !$count || $length < 6 + 16 * $count} {return 0}
            for {set i 0} {$i < $count} {incr i} {
                binary scan $bytes @[expr {14 + 16 * $i}]iuiu size offset
                if {!$size || $offset < 6 + 16 * $count || $offset + $size > $length} {return 0}
            }
            return 1
        }
        font/woff2 {
            return [expr {$length >= 48 && [string range $bytes 0 3] eq "wOF2" &&
                [binary scan $bytes @8IuSu size count] == 2 && $length == $size && $count}]
        }
    }
    return 0
}

# Allow only static SVG. Parse decoded attributes and text so numeric character
# references cannot hide active content, external resources or event handlers.
proc ::ttrek::web::cdn::static_svg {xml} {
    package require tdom 0.9.6
    if {[regexp -nocase {<!DOCTYPE|<!ENTITY|<\?(?!xml\s)} $xml] ||
        [catch {dom parse -paramentityparsing never $xml} doc]} {return 0}
    try {
        set root [$doc documentElement]
        if {[$root nodeName] ne "svg"} {return 0}
        foreach node [linsert [$root selectNodes {.//*}] 0 $root] {
            set tag [$node nodeName]
            if {[$node namespaceURI] ni {{} http://www.w3.org/2000/svg} || $tag ni {
                svg g defs symbol use switch view path rect circle ellipse line polyline polygon
                text tspan textPath linearGradient radialGradient stop pattern clipPath mask marker
                title desc style filter feBlend feColorMatrix feComponentTransfer feComposite
                feConvolveMatrix feDiffuseLighting feDisplacementMap feDistantLight feDropShadow
                feFlood feFuncA feFuncB feFuncG feFuncR feGaussianBlur feMerge feMergeNode
                feMorphology feOffset fePointLight feSpecularLighting feSpotLight feTile feTurbulence
            }} {return 0}
            set values {}
            if {$tag eq "style"} {lappend values [$node asText]}
            foreach attr [$node selectNodes {@*}] {
                lassign $attr key value
                if {[regexp -nocase {(^|:)on|^xml:base$} $key] ||
                    ([regexp -nocase {(^|:)href$} $key] && ![regexp {^#[-\w:.]+$} $value])} {return 0}
                lappend values $value
            }
            foreach value $values {
                set css [regsub -all {/\*.*?\*/} $value {}]
                set other [regsub -all -nocase {url\(\s*(?:"#[-\w:.]+"|'#[-\w:.]+'|#[-\w:.]+)\s*\)} $css {}]
                if {[regexp -nocase {@import|(?:url|image-set)\s*\(|\\|/\*} $other]} {return 0}
            }
        }
        return 1
    } finally {$doc delete}
}

# Literal stylesheet and module references resolve within the same owner's
# directory. Applications may use dynamic imports with host-supplied URLs.
proc ::ttrek::web::cdn::validate_files {root paths} {
    foreach path $paths {
        set bytes [read_file $root $path]
        switch -- [mime $path] {
            text/css {
                set source [regsub -all {/\*.*?\*/} $bytes {}]
                set references [regexp -all -inline -nocase {(?:\murl\(\s*["']?|@import\s+["'])([^"'\s)]+)} $source]
            }
            text/javascript {
                set references [regexp -all -inline {(?:\mimport\s*\(?\s*|\mfrom\s*)["']([./][^"'\s]+)["']} $bytes]
            }
            default {continue}
        }
        foreach {match ref} $references {
            if {[regexp -nocase {^(?:data:|#)} $ref]} continue
            set target [lindex [split $ref ?#] 0]
            set dir [file dirname $path]
            if {[regexp {^(?:/|[A-Za-z]+:)} $target]} {error "Expected a relative CDN dependency in $path: $ref"}
            foreach part [split $target /] {
                if {$part eq "."} continue
                if {$part eq ".."} {
                    set dir [file dirname $dir]
                    if {$dir eq "."} {error "CDN dependency escapes its owner: $ref"}
                } else {append dir / $part}
            }
            if {$dir ni $paths} {error "Undeclared CDN dependency in $path: $ref"}
        }
    }
}

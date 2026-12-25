if {![package vsatisfies [package provide Tcl] 9.1-10]} {return}
package ifneeded ttrek-web-cdn 0.1.0 [list source [file join $dir library cdn.tcl]]

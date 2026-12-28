#+build linux, freebsd, netbsd, openbsd
package desktop

import "core:os"
import "core:strings"
import "core:sys/posix"
import "src:logs"

// Gives the character type locale a UTF-8 codeset when it has none.
@(private)
repair_locale :: proc() {
	for name in ([]cstring{"LC_ALL", "LC_CTYPE", "LANG"}) {
		value := os.get_env(string(name), context.temp_allocator)
		if value == "" {
			continue
		}
		if fixed, changed := utf8_locale(value); changed {
			// LANG is left alone: it also sets the other categories.
			target := name if name == "LC_ALL" else "LC_CTYPE"
			logs.debug(.App, "%s has no character set, using %s for this process", value, fixed)
			posix.setenv(target, strings.clone_to_cstring(fixed, context.temp_allocator), true)
		}
		return
	}
}

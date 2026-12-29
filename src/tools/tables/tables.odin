package tables

import "core:strings"
import "src:catalogue"
import "src:logs"

// The tables of the documentation, in Markdown.
write_tables :: proc(list: ^catalogue.Catalogue, to: ^strings.Builder) {
	for section, i in list.sections {
		strings.write_string(to, "\n### ")
		strings.write_string(to, section.title)
		strings.write_string(to, "\n\n")
		if section.text != "" {
			strings.write_string(to, section.text)
			strings.write_string(to, "\n\n")
		}

		strings.write_string(to, "| Model | What to look at | Triangles | Licence |\n")
		strings.write_string(to, "|---|---|---|---|\n")
		for entry in list.entries {
			if entry.section != i {
				continue
			}
			for field in ([]string{entry.name, entry.note, entry.triangles, entry.licence}) {
				strings.write_string(to, "| ")
				strings.write_string(to, field)
				strings.write_string(to, " ")
			}
			strings.write_string(to, "|\n")
		}
	}
	strings.write_string(to, "\n")
}

BEGIN :: "<!-- Made from assets/models/catalogue.txt by `just catalogue`. -->\n"
END :: "<!-- End of the catalogue. -->\n"

// `document` with the tables between its two marks made anew. False without them.
update_document :: proc(
	list: ^catalogue.Catalogue,
	document: string,
	allocator := context.allocator,
) -> (
	updated: string,
	ok: bool,
) {
	begin, end := strings.index(document, BEGIN), strings.index(document, END)
	if begin < 0 || end < begin {
		logs.debug(
			.Load,
			"the document lacks the marks of the catalogue, begin at %d, end at %d",
			begin,
			end,
		)
		return "", false
	}

	builder := strings.builder_make(allocator)
	strings.write_string(&builder, document[:begin + len(BEGIN)])
	write_tables(list, &builder)
	strings.write_string(&builder, document[end:])
	return strings.to_string(builder), true
}

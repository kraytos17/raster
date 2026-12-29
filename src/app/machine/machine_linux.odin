package machine

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import linux "core:sys/linux"

@(private = "file")
THROTTLED :: "/sys/devices/system/cpu/cpu0/thermal_throttle/package_throttle_total_time_ms"

// Where the readings are, looked for once.
@(private = "file")
Sources :: struct {
	found:              bool,
	cpus:               int,
	temperature:        [64]u8, // a path
	temperature_length: int, // 0 without one
}

@(private = "file")
sources: Sources

// Takes a fraction of a millisecond. For one thread at a time.
read :: proc() -> Reading {
	if !sources.found {
		find_sources()
	}

	reading: Reading
	total, count := 0, 0
	buffer: [96]u8
	for cpu in 0 ..< sources.cpus {
		// One that is switched off has no frequency.
		if khz, ok := read_number(frequency_path(buffer[:], cpu)); ok {
			total += khz
			count += 1
		}
	}
	if count > 0 {
		reading.mhz = total / count / 1000
	}
	if sources.temperature_length > 0 {
		path := string(sources.temperature[:sources.temperature_length])
		if millidegrees, ok := read_number(path); ok {
			reading.celsius = millidegrees / 1000
		}
	}
	if ms, ok := read_number(THROTTLED); ok {
		reading.throttled_ms = ms
	}
	return reading
}

@(private = "file")
find_sources :: proc() {
	sources.found = true
	buffer: [96]u8
	for os.exists(frequency_path(buffer[:], sources.cpus)) {
		sources.cpus += 1
	}
	// Other zones are not the processor, and some take milliseconds to read.
	if find_temperature("/sys/class/thermal/thermal_zone%d/type", {"x86_pkg_temp"}, "temp") {
		return
	}

	sensors := []string{"coretemp", "k10temp", "zenpower"}
	find_temperature("/sys/class/hwmon/hwmon%d/name", sensors, "temp1_input")
}

// Remembers `value` beside the first file `format` gives, by number, that holds one of
// `names`.
@(private = "file")
find_temperature :: proc(format: string, names: []string, value: string) -> bool {
	MOST :: 64
	for number in 0 ..< MOST {
		path_buffer: [64]u8
		path := fmt.bprintf(path_buffer[:], format, number)
		text_buffer: [32]u8
		text := read_text(path, text_buffer[:]) or_continue
		for name in names {
			if text == name {
				directory := path[:strings.last_index_byte(path, '/')]
				found := fmt.bprintf(sources.temperature[:], "%s/%s", directory, value)
				sources.temperature_length = len(found)
				return true
			}
		}
	}
	return false
}

@(private = "file")
frequency_path :: proc(buffer: []u8, cpu: int) -> string {
	return fmt.bprintf(buffer, "/sys/devices/system/cpu/cpu%d/cpufreq/scaling_cur_freq", cpu)
}

@(private = "file")
read_number :: proc(path: string) -> (value: int, ok: bool) {
	buffer: [32]u8
	text := read_text(path, buffer[:]) or_return
	return strconv.parse_int(text, 10)
}

// The start of a file, without the line break at its end. Raw syscalls, so
// readings from the frame loop allocate nothing.
@(private = "file")
read_text :: proc(path: string, buffer: []u8) -> (text: string, ok: bool) {
	name: [128]u8
	if len(path) >= len(name) {
		return "", false
	}

	copy(name[:], path)
	fd, open_err := linux.open((cstring)(raw_data(name[:])), {})
	if open_err != .NONE {
		return "", false
	}

	defer linux.close(fd)
	length, read_err := linux.read(fd, buffer)
	if read_err != .NONE || length < 0 {
		return "", false
	}
	return strings.trim_space(string(buffer[:length])), true
}

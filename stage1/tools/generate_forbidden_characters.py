import re
import sys

source = open(sys.argv[1]).read()

def read_array(name):
    match = re.search(r'let ' + name + r' = \[\|(.*?)\|\]', source, re.S)
    body = match.group(1)
    return [item.strip() for item in body.split(';') if item.strip()]

def read_integers(name):
    return [int(item, 0) for item in read_array(name)]

def read_strings(name):
    return [re.fullmatch(r'"([^"\\]*)"', item).group(1) for item in read_array(name)]

def show_code_point(code):
    return '0x%04X' % code

bounds = read_integers('forbidden')
ranges = [
    'CodeRange(start: %s, stop: %s)' % (show_code_point(start), show_code_point(stop))
    for start, stop in zip(bounds[0::2], bounds[1::2])
]
lines = ['type CodeRange(start: UInt32, stop: UInt32)', '']
lines.append('let forbidden_ranges: Array[CodeRange, %d] = [' % len(ranges))
for start in range(0, len(ranges), 3):
    lines.append('  ' + ', '.join(ranges[start:start + 3]) + ',')
lines += [']', '', 'fn find_forbidden_name(code: UInt32) -> Option[view String] {', '  match code {']
for code, name in zip(read_integers('forbidden_name_keys'), read_strings('forbidden_name_values')):
    lines.append('    %s => Some("%s")' % (show_code_point(code), name))
lines += ['    _ => None', '  }', '}']
print('\n'.join(lines))

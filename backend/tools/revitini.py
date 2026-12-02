"""Adds settings to Revit.ini files that do not have them yet; settings already there (for example chosen
in Revit's Options dialog) are kept. Revit.ini is UTF-16 with a byte order mark and Windows line ends.

    python3 -I revitini.py FILE SECTION KEY=VALUE...      e.g.  revitini.py Revit.ini Graphics Antialiasing=1

A missing file or section is created. Prints the keys it added.
"""
import os
import sys


def read_lines(path):
    if not os.path.exists(path):
        return []
    return open(path, 'rb').read().decode('utf-16').split('\r\n')


def add_missing_settings(lines, section, settings):
    """Returns the lines with every KEY=VALUE of settings that the section lacks, and the keys added."""
    header = '[' + section + ']'
    if header not in (line.strip() for line in lines):
        lines = lines + [header]
    start = next(index for index, line in enumerate(lines) if line.strip() == header) + 1
    end = next((index for index in range(start, len(lines)) if lines[index].startswith('[')), len(lines))
    present = {line.split('=', 1)[0].strip() for line in lines[start:end] if '=' in line}
    added = [setting for setting in settings if setting.split('=', 1)[0] not in present]
    return lines[:start] + added + lines[start:], [setting.split('=', 1)[0] for setting in added]


def main():
    path, section, settings = sys.argv[1], sys.argv[2], sys.argv[3:]
    lines, added = add_missing_settings(read_lines(path), section, settings)
    if added:
        open(path, 'wb').write('\r\n'.join(lines).encode('utf-16'))
    print(' '.join(added))


if __name__ == '__main__':
    main()

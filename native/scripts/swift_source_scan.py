"""Small lexical view for architecture guards, not a Swift semantic parser.

Comments and string text are blanked without moving lines/columns. Executable
string interpolations remain code, including interpolations in raw strings.
Both sides of conditional compilation are deliberately inspected.
"""
import re

STRING_START = re.compile(r'(#{0,16})("""|")')

class SwiftSourceError(ValueError):
    pass


def code_only(source):
    result = list(source)

    def blank(start, end):
        for position in range(start, end):
            if result[position] not in "\r\n":
                result[position] = " "

    def string(start, hashes, quote):
        opening = hashes + quote
        closing = quote + hashes
        interpolation = "\\" + hashes + "("
        escape = "\\" + hashes
        blank(start, start + len(opening))
        position = start + len(opening)
        while position < len(source):
            if source.startswith(closing, position):
                blank(position, position + len(closing))
                return position + len(closing)
            if source.startswith(interpolation, position):
                blank(position, position + len(interpolation))
                position = code(position + len(interpolation), interpolation=True)
            elif source.startswith(escape, position):
                end = min(len(source), position + len(escape) + 1)
                blank(position, end)
                position = end
            else:
                blank(position, position + 1)
                position += 1
        raise SwiftSourceError("Unterminated string literal")

    def code(start, interpolation=False):
        position, parentheses = start, 1
        while position < len(source):
            if source.startswith("//", position):
                end = source.find("\n", position)
                end = len(source) if end < 0 else end
                blank(position, end)
                position = end
            elif source.startswith("/*", position):
                end, depth = position + 2, 1
                while end < len(source) and depth:
                    if source.startswith("/*", end):
                        depth += 1
                        end += 2
                    elif source.startswith("*/", end):
                        depth -= 1
                        end += 2
                    else:
                        end += 1
                if depth:
                    raise SwiftSourceError("Unterminated block comment")
                blank(position, end)
                position = end
            else:
                literal = STRING_START.match(source, position)
                if literal:
                    position = string(position, *literal.groups())
                    continue
                if interpolation:
                    if source[position] == "(":
                        parentheses += 1
                    elif source[position] == ")":
                        parentheses -= 1
                        if parentheses == 0:
                            blank(position, position + 1)
                            return position + 1
                position += 1
        if interpolation:
            raise SwiftSourceError("Unterminated string interpolation")
        return position

    code(0)
    return "".join(result)


def declaration_body(code, name):
    """Return exactly one named type's body and original character offset."""
    pattern = r"\b(?:struct|enum|class|actor)\s+" + re.escape(name) + r"\b[^{}]*\{"
    declarations = list(re.finditer(pattern, code))
    if len(declarations) != 1:
        raise SwiftSourceError(f"Expected exactly one declaration of {name}; found {len(declarations)}")
    return braced_body(code, declarations[0].end(), name)


def extension_bodies(code, name):
    pattern = r"\bextension\s+" + re.escape(name) + r"\b[^{}]*\{"
    return [braced_body(code, match.end(), name) for match in re.finditer(pattern, code)]


def braced_body(code, start, name):
    position, depth = start, 1
    while position < len(code):
        if code[position] == "{":
            depth += 1
        elif code[position] == "}":
            depth -= 1
            if depth == 0:
                return code[start:position], start
        position += 1
    raise SwiftSourceError(f"Unterminated declaration of {name}")


def identifiers(code):
    return re.finditer(r"\b[A-Za-z_][A-Za-z_0-9]*\b", code)

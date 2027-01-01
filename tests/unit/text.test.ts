import { describe, it, expect } from 'vitest'
import { sourcedBash, sourcedBashNoTrimStart, bashExitCode, sourceScript } from "../helpers"
import { urlLink } from "../helpers/link";

describe('text utilities', () => {

    describe("Test Utility Usage", () => {


        it("test", () => {

            const step1 = sourceScript("text.sh"); // sourced file
            const util = step1("do_something"); // add fn
            const api = util(); // add parameters

            /** API Surface */
            expect(typeof api.success).toBe("function")
            expect(typeof api.failure).toBe("function")
            expect(typeof api.returns).toBe("function")
            expect(typeof api.stdErrReturns).toBe("function")
            expect(typeof api.returnsTrimmed).toBe("function")
            expect(typeof api.stdErrReturnsTrimmed).toBe("function")
            expect(typeof api.contains).toBe("function")
            expect(typeof api.stdErrContains).toBe("function")

        });
    })


    describe('lc()', () => {
        it('should convert uppercase to lowercase', () => {
            const result = sourcedBash('./utils/text.sh', 'lc "HELLO WORLD"')
            expect(result).toBe('hello world')
        })

        it('should convert mixed case to lowercase', () => {
            const result = sourcedBash('./utils/text.sh', 'lc "HeLLo WoRLd"')
            expect(result).toBe('hello world')
        })

        it('should handle already lowercase text', () => {
            const result = sourcedBash('./utils/text.sh', 'lc "hello"')
            expect(result).toBe('hello')
        })

        it('should handle empty string', () => {
            const result = sourcedBash('./utils/text.sh', 'lc ""')
            expect(result).toBe('')
        })

        it('should handle special characters', () => {
            const result = sourcedBash('./utils/text.sh', 'lc "HELLO-WORLD_123"')
            expect(result).toBe('hello-world_123')
        })
    })

    describe('contains()', () => {
        it('should return 0 when substring is found', () => {
            const exitCode = bashExitCode('source ./utils/text.sh && contains "world" "hello world"')
            expect(exitCode).toBe(0)
        })

        it('should return 1 when substring is not found', () => {
            const exitCode = bashExitCode('source ./utils/text.sh && contains "foo" "hello world"')
            expect(exitCode).toBe(1)
        })

        it('should return 1 for empty content', () => {
            const exitCode = bashExitCode('source ./utils/text.sh && contains "hello" ""')
            expect(exitCode).toBe(1)
        })

        it('should be case sensitive', () => {
            const exitCode = bashExitCode('source ./utils/text.sh && contains "hello" "Hello"')
            expect(exitCode).toBe(1)
        })
    })

    describe('starts_with()', () => {
        it('should return 0 when string starts with prefix', () => {
            const exitCode = bashExitCode('source ./utils/text.sh && starts_with "hello" "hello world"')
            expect(exitCode).toBe(0)
        })

        it('should return 1 when string does not start with prefix', () => {
            const exitCode = bashExitCode('source ./utils/text.sh && starts_with "world" "hello world"')
            expect(exitCode).toBe(1)
        })

        it('should error on empty content', () => {
            // Function requires non-empty content (uses ${2:?...} parameter expansion)
            const exitCode = bashExitCode('source ./utils/text.sh && empty="" && starts_with "hello" "$empty" 2>/dev/null')
            expect(exitCode).toBe(127) // bash error code for parameter expansion failure
        })

        it('should be case sensitive', () => {
            const exitCode = bashExitCode('source ./utils/text.sh && starts_with "hello" "Hello"')
            expect(exitCode).toBe(1)
        })
    })

    describe('strip_before()', () => {
        it('should remove text before first occurrence of pattern', () => {
            const result = sourcedBash('./utils/text.sh', 'strip_before "-" "hello-world-test"')
            expect(result).toBe('world-test')
        })

        it('should return original if pattern not found', () => {
            const result = sourcedBash('./utils/text.sh', 'strip_before "-" "hello"')
            expect(result).toBe('hello')
        })

        it('should handle multiple occurrences (strip first only)', () => {
            const result = sourcedBash('./utils/text.sh', 'strip_before "-" "a-b-c-d"')
            expect(result).toBe('b-c-d')
        })
    })

    describe('strip_before_last()', () => {
        it('should remove text before last occurrence of pattern', () => {
            const result = sourcedBash('./utils/text.sh', 'strip_before_last "-" "hello-world-test"')
            expect(result).toBe('test')
        })

        it('should return original if pattern not found', () => {
            const result = sourcedBash('./utils/text.sh', 'strip_before_last "-" "hello"')
            expect(result).toBe('hello')
        })

        it('should handle single occurrence', () => {
            const result = sourcedBash('./utils/text.sh', 'strip_before_last "-" "hello-world"')
            expect(result).toBe('world')
        })
    })

    describe('strip_after()', () => {
        it('should remove text after first occurrence of pattern', () => {
            const result = sourcedBash('./utils/text.sh', 'strip_after "-" "hello-world-test"')
            expect(result).toBe('hello')
        })

        it('should return original if pattern not found', () => {
            const result = sourcedBash('./utils/text.sh', 'strip_after "-" "hello"')
            expect(result).toBe('hello')
        })

        it('should handle multiple occurrences (strip after first)', () => {
            const result = sourcedBash('./utils/text.sh', 'strip_after "-" "a-b-c-d"')
            expect(result).toBe('a')
        })
    })

    describe('strip_after_last()', () => {
        it('should remove text after last occurrence of pattern', () => {
            const result = sourcedBash('./utils/text.sh', 'strip_after_last "-" "hello-world-test"')
            expect(result).toBe('hello-world')
        })

        it('should return original if pattern not found', () => {
            const result = sourcedBash('./utils/text.sh', 'strip_after_last "-" "hello"')
            expect(result).toBe('hello')
        })

        it('should handle single occurrence', () => {
            const result = sourcedBash('./utils/text.sh', 'strip_after_last "-" "hello-world"')
            expect(result).toBe('hello')
        })
    })

    describe('ensure_starting()', () => {
        it('should add prefix if not present', () => {
            const result = sourcedBash('./utils/text.sh', 'ensure_starting "hello-" "world"')
            expect(result).toBe('hello-world')
        })

        it('should not duplicate prefix if already present', () => {
            const result = sourcedBash('./utils/text.sh', 'ensure_starting "hello-" "hello-world"')
            expect(result).toBe('hello-world')
        })

        it('should error on empty string', () => {
            // Function requires non-empty content (uses ${2:?-} parameter expansion)
            const exitCode = bashExitCode('source ./utils/text.sh && empty="" && ensure_starting "prefix" "$empty" 2>/dev/null')
            expect(exitCode).toBe(127) // bash error code for parameter expansion failure
        })
    })

    describe('has_characters()', () => {
        it('should return 0 when content contains one of the specified characters', () => {
            const exitCode = bashExitCode('source ./utils/text.sh && has_characters "aeiou" "hello"')
            expect(exitCode).toBe(0)
        })

        it('should return 1 when content does not contain any of the specified characters', () => {
            const exitCode = bashExitCode('source ./utils/text.sh && has_characters "xyz" "hello"')
            expect(exitCode).toBe(1)
        })

        it('should return 0 when checking for special characters', () => {
            const exitCode = bashExitCode('source ./utils/text.sh && has_characters "-_" "hello-world"')
            expect(exitCode).toBe(0)
        })

        it('should error when content is empty', () => {
            // Function requires non-empty content (uses ${2:?...} parameter expansion)
            const exitCode = bashExitCode('source ./utils/text.sh && empty="" && has_characters "abc" "$empty" 2>/dev/null')
            expect(exitCode).toBe(127) // bash error code for parameter expansion failure
        })
    })

    describe('trim()', () => {
        it('should remove leading and trailing whitespace', () => {
            const result = sourcedBash('./utils/text.sh', 'trim "  hello world  "')
            expect(result).toBe('hello world')
        })

        it('should handle only leading whitespace', () => {
            const result = sourcedBash('./utils/text.sh', 'trim "  hello"')
            expect(result).toBe('hello')
        })

        it('should handle only trailing whitespace', () => {
            const result = sourcedBash('./utils/text.sh', 'trim "hello  "')
            expect(result).toBe('hello')
        })

        it('should handle string with only whitespace', () => {
            const result = sourcedBash('./utils/text.sh', 'trim "   "')
            expect(result).toBe('')
        })

        it('should handle empty string', () => {
            const result = sourcedBash('./utils/text.sh', 'trim ""')
            expect(result).toBe('')
        })

        it('should preserve internal whitespace', () => {
            const result = sourcedBash('./utils/text.sh', 'trim "  hello   world  "')
            expect(result).toBe('hello   world')
        })

        it('should handle tabs', () => {
            // Use $'...' syntax for bash to interpret escape sequences
            const result = sourcedBash('./utils/text.sh', "trim $'\\t\\thello\\t\\t'")
            expect(result).toBe('hello')
        })
    })

    describe('indent()', () => {
        it('should indent single line with specified indentation', () => {
            const result = sourcedBashNoTrimStart('./utils/text.sh', 'indent "  " "hello"')
            expect(result).toBe('  hello')
        })

        it('should indent with custom indentation string', () => {
            const result = sourcedBashNoTrimStart('./utils/text.sh', 'indent "    " "hello"')
            expect(result).toBe('    hello')
        })

        it('should indent multiple lines', () => {
            const result = sourcedBashNoTrimStart('./utils/text.sh', "indent '  ' $'line1\\nline2'")
            expect(result).toContain('  line1')
            expect(result).toContain('  line2')
        })

        it('should handle tab indentation', () => {
            const result = sourcedBashNoTrimStart('./utils/text.sh', "indent $'\\t' 'hello'")
            expect(result).toContain('\thello')
        })
    })

    describe('char_width()', () => {
        it('should calculate width of plain text', () => {
            const result = sourcedBash('./utils/text.sh', 'char_width "hello world"')
            expect(result).toBe('11')
        })

        it('should handle empty string', () => {
            const result = sourcedBash('./utils/text.sh', 'char_width ""')
            expect(result).toBe('0')
        })

        it('should ignore ANSI color codes', () => {
            const result = sourcedBash('./utils/text.sh', 'text=$(printf "\\e[31mred text\\e[0m") && char_width "$text"')
            expect(result).toBe('8') // "red text" = 8 characters
        })

        it('should ignore multiple ANSI codes', () => {
            const result = sourcedBash('./utils/text.sh', 'text=$(printf "\\e[1m\\e[31mbold red\\e[0m") && char_width "$text"')
            expect(result).toBe('8') // "bold red" = 8 characters
        })

        it('should handle text with tabs', () => {
            const result = sourcedBash('./utils/text.sh', "char_width $'hello\\tworld'")
            expect(result).toBe('14') // "hello" (5) + tab (4) + "world" (5) = 14
        })

        it('should handle complex escape sequences', () => {
            const result = sourcedBash('./utils/text.sh', 'text=$(printf "\\e[1;31mtext\\e[0m") && char_width "$text"')
            expect(result).toBe('4') // "text" = 4 characters
        })
    })

    describe('is_start_of_escape_sequence()', () => {
        it('should return 0 for text ending with ESC', () => {
            const exitCode = bashExitCode('source ./utils/text.sh && text=$(printf "hello\\e") && is_start_of_escape_sequence "$text"')
            expect(exitCode).toBe(0)
        })

        it('should return 1 for text not ending with ESC', () => {
            const exitCode = bashExitCode('source ./utils/text.sh && is_start_of_escape_sequence "hello"')
            expect(exitCode).toBe(1)
        })

        it('should return 1 for empty string', () => {
            const exitCode = bashExitCode('source ./utils/text.sh && is_start_of_escape_sequence ""')
            expect(exitCode).toBe(1)
        })

        it('should return 1 for text ending with normal character', () => {
            const exitCode = bashExitCode('source ./utils/text.sh && is_start_of_escape_sequence "test"')
            expect(exitCode).toBe(1)
        })
    })

    describe('is_part_of_escape_sequence()', () => {
        it('should return 0 when inside incomplete CSI sequence', () => {
            const exitCode = bashExitCode('source ./utils/text.sh && text=$(printf "\\e[3") && is_part_of_escape_sequence "$text"')
            expect(exitCode).toBe(0)
        })

        it('should return 1 when not in escape sequence', () => {
            const exitCode = bashExitCode('source ./utils/text.sh && is_part_of_escape_sequence "hello"')
            expect(exitCode).toBe(1)
        })

        it('should return 1 for empty string', () => {
            const exitCode = bashExitCode('source ./utils/text.sh && is_part_of_escape_sequence ""')
            expect(exitCode).toBe(1)
        })

        it('should return 0 when inside incomplete OSC sequence', () => {
            const exitCode = bashExitCode('source ./utils/text.sh && text=$(printf "\\e]8;;") && is_part_of_escape_sequence "$text"')
            expect(exitCode).toBe(0)
        })

        it('should return 1 after complete CSI sequence', () => {
            const exitCode = bashExitCode('source ./utils/text.sh && text=$(printf "\\e[31m more") && is_part_of_escape_sequence "$text"')
            expect(exitCode).toBe(1)
        })
    })

    describe('strip_escape_sequences()', () => {
        it('should return plain text unchanged', () => {
            const result = sourcedBash('./utils/text.sh', 'strip_escape_sequences "hello world"')
            expect(result).toBe('hello world')
        })

        it('should handle empty string', () => {
            const result = sourcedBash('./utils/text.sh', 'strip_escape_sequences ""')
            expect(result).toBe('')
        })

        it('should strip ANSI color codes', () => {
            const result = sourcedBash('./utils/text.sh', 'text=$(printf "\\e[31mred text\\e[0m") && strip_escape_sequences "$text"')
            expect(result).toBe('red text')
        })

        it('should strip multiple ANSI codes', () => {
            const result = sourcedBash('./utils/text.sh', 'text=$(printf "\\e[1m\\e[31mbold red\\e[0m normal") && strip_escape_sequences "$text"')
            expect(result).toBe('bold red normal')
        })

        it('should strip OSC8 hyperlink sequences', () => {
            const result = sourcedBash('./utils/text.sh', 'text=$(printf "\\e]8;;https://example.com\\e\\\\\\\\link text\\e]8;;\\e\\\\\\\\") && strip_escape_sequences "$text"')
            expect(result).toBe('link text')
        })

        it('should handle text with escape sequences at different positions', () => {
            const result = sourcedBash('./utils/text.sh', 'text=$(printf "\\e[31mstart\\e[0m middle \\e[32mend\\e[0m") && strip_escape_sequences "$text"')
            expect(result).toBe('start middle end')
        })

        it('should handle complex escape sequences', () => {
            const result = sourcedBash('./utils/text.sh', 'text=$(printf "\\e[1;31;40mcomplex\\e[0m") && strip_escape_sequences "$text"')
            expect(result).toBe('complex')
        })

        it('should return empty string for content with only escape sequences', () => {
            const result = sourcedBash('./utils/text.sh', 'text=$(printf "\\e[31m\\e[0m\\e[1m\\e[0m") && strip_escape_sequences "$text"')
            expect(result).toBe('')
        })

        it('should preserve internal spaces', () => {
            const result = sourcedBash('./utils/text.sh', 'text=$(printf "\\e[31mhello  \\e[0m  world") && strip_escape_sequences "$text"')
            expect(result).toBe('hello    world')
            expect(result).toContain('    ') // 4 spaces between words
        })

        it('should handle OSC52 clipboard sequences with BEL terminator', () => {
            // OSC52 format: ESC]52;c;base64_data BEL
            const result = sourcedBash('./utils/text.sh', 'text=$(printf "before\\e]52;c;aGVsbG8=\\aafter") && strip_escape_sequences "$text"')
            expect(result).toBe('beforeafter')
        })

        it('should handle OSC sequences with ESC backslash terminator', () => {
            // OSC format: ESC]...ESC\ (String Terminator)
            // Using $'...' ANSI-C quoting with \x1b for ESC and \x5c for backslash
            const result = sourcedBash('./utils/text.sh', "text=$'before\\x1b]1;title\\x1b\\x5cafter' && strip_escape_sequences \"$text\"")
            expect(result).toBe('beforeafter')
        })

        it('should strip cursor movement sequences', () => {
            const result = sourcedBash('./utils/text.sh', 'text=$(printf "hello\\e[2Jworld") && strip_escape_sequences "$text"')
            expect(result).toBe('helloworld')
        })

        it('should handle text with newlines and escape sequences', () => {
            const result = sourcedBash('./utils/text.sh', 'text=$(printf "\\e[31mline1\\e[0m\\nline2") && strip_escape_sequences "$text"')
            expect(result).toContain('line1')
            expect(result).toContain('line2')
        })
    })

    describe('trim_each()', () => {
        describe('by-value mode (direct content)', () => {
            it('should trim leading and trailing whitespace from each line', () => {
                const result = sourcedBash('./utils/text.sh', 'trim_each "  line1  \n  line2  \n  line3  "')
                expect(result).toBe('line1\nline2\nline3')
            })

            it('should handle empty string', () => {
                const result = sourcedBash('./utils/text.sh', 'trim_each ""')
                expect(result).toBe('')
            })

            it('should handle single line like regular trim()', () => {
                const result = sourcedBash('./utils/text.sh', 'trim_each "  single line  "')
                expect(result).toBe('single line')
            })

            it('should convert lines with only whitespace to empty lines', () => {
                const result = sourcedBash('./utils/text.sh', 'trim_each "line1\n   \nline3"')
                expect(result).toBe('line1\n\nline3')
            })

            it('should preserve multiple consecutive newlines', () => {
                const result = sourcedBash('./utils/text.sh', 'trim_each "line1\n\n\nline2"')
                const lines = result.split('\n')
                expect(lines.length).toBe(4)
                expect(lines[0]).toBe('line1')
                expect(lines[1]).toBe('')
                expect(lines[2]).toBe('')
                expect(lines[3]).toBe('line2')
            })

            it('should preserve trailing empty lines using by-reference mode', () => {
                // By-reference mode avoids command substitution and properly preserves
                // trailing empty lines. Input has: line1, line2, empty line (3 lines total)
                const exitCode = bashExitCode(
                    `source ./utils/text.sh && ` +
                    `content=$'  line1  \\n  line2  \\n\\n' && ` +
                    `trim_each content && ` +
                    `test "$content" = $'line1\\nline2\\n'`
                )
                expect(exitCode).toBe(0)
            })

            it('should handle trailing empty lines correctly (by-value has bash limitation)', () => {
                // Note: When using by-value mode via command substitution $(...),
                // bash strips trailing newlines. This is a fundamental bash limitation.
                // The function correctly outputs "line1\nline2\n" but $() strips the trailing \n.
                // Use by-reference mode when trailing empty lines must be preserved.
                const result = sourcedBash('./utils/text.sh', `trim_each $'line1\\nline2\\n\\n'`)
                const lines = result.split('\n')
                // Command substitution strips trailing newlines - 2 lines in result
                expect(lines.length).toBe(2)
                expect(lines[0]).toBe('line1')
                expect(lines[1]).toBe('line2')
            })

            it('should handle content with no newlines', () => {
                const result = sourcedBash('./utils/text.sh', 'trim_each "  no newlines  "')
                expect(result).toBe('no newlines')
            })

            it('should handle mixed whitespace (tabs, spaces)', () => {
                const result = sourcedBash('./utils/text.sh', "trim_each $'\\t  line1  \\t\\n  \\tline2\\t  '")
                expect(result).toBe('line1\nline2')
            })

            it('should handle content that looks like variable names', () => {
                const result = sourcedBash('./utils/text.sh', 'trim_each "  my_var  \n  another_name  "')
                expect(result).toBe('my_var\nanother_name')
            })
        })

        describe('by-reference mode (variable name)', () => {
            it('should trim each line in-place when given a variable name', () => {
                const exitCode = bashExitCode(
                    `source ./utils/text.sh && ` +
                    `content=$'  line1  \\n  line2  \\n  line3  ' && ` +
                    `trim_each content && ` +
                    `test "$content" = $'line1\\nline2\\nline3'`
                )
                expect(exitCode).toBe(0)
            })

            it('should modify the original variable', () => {
                const result = sourcedBash(
                    './utils/text.sh',
                    `content=$'  foo  \\n  bar  ' && trim_each content && echo "$content"`
                )
                expect(result).toBe('foo\nbar')
            })

            it('should handle variable with empty string', () => {
                const exitCode = bashExitCode(
                    'source ./utils/text.sh && ' +
                    'content="" && ' +
                    'trim_each content && ' +
                    'test "$content" = ""'
                )
                expect(exitCode).toBe(0)
            })

            it('should handle variable with single line', () => {
                const result = sourcedBash(
                    './utils/text.sh',
                    'content="  single  " && trim_each content && echo "$content"'
                )
                expect(result).toBe('single')
            })

            it('should preserve multiple newlines in variable', () => {
                const result = sourcedBash(
                    './utils/text.sh',
                    `content=$'line1\\n\\n\\nline2' && trim_each content && echo "$content"`
                )
                const lines = result.split('\n')
                expect(lines.length).toBe(4)
                expect(lines[0]).toBe('line1')
                expect(lines[3]).toBe('line2')
            })

            it('should fall back to value mode for nonexistent variable', () => {
                // If variable doesn't exist, should treat as literal string
                const result = sourcedBash('./utils/text.sh', 'trim_each "  nonexistent_var_123  "')
                expect(result).toBe('nonexistent_var_123')
            })
        })

        describe('edge cases and error conditions', () => {
            it('should handle lines with leading tabs and trailing spaces', () => {
                const result = sourcedBash('./utils/text.sh', "trim_each $'\\t\\tline1  \\n  line2\\t\\t'")
                expect(result).toBe('line1\nline2')
            })

            it('should handle real-world multi-line content', () => {
                // Note: trim_each removes ALL leading/trailing whitespace from each line
                // So internal indentation is also removed
                const result = sourcedBash('./utils/text.sh', `trim_each $'  function foo()  \\n    echo "bar"  \\n  end  '`)
                expect(result).toBe('function foo()\necho "bar"\nend')
            })

            it('should handle content with special characters', () => {
                // Note: In bash $'...', $ is literal (not expanded), so we don't need to escape it
                // Using \$ would actually preserve the backslash since \$ is not a recognized escape in $'...'
                const result = sourcedBash('./utils/text.sh', `trim_each $'  \$HOME  \\n  *.*  \\n  [a-z]  '`)
                expect(result).toBe('$HOME\n*.*\n[a-z]')
            })

            it('should not crash on very long content', () => {
                // Use 100 chars instead of 1000 to avoid command line length issues
                const longLine = 'a'.repeat(100)
                const result = sourcedBash('./utils/text.sh', `line="${longLine}" && trim_each "  \${line}  " && echo "success"`)
                expect(result).toContain('success')
            })
        })
    })
})

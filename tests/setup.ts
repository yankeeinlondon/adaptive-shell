/**
 * Vitest setup file
 *
 * This file is automatically run before each test file.
 * It registers custom matchers for the bash testing framework and keeps the
 * tests apart from the host's home directory and settings.
 */

import { afterAll } from "vitest";
import { enterSandbox } from "./helpers/sandbox";
import { setupBashMatchers } from "./helpers/vitest-matchers";

// Register custom matchers globally
setupBashMatchers();

// Before the test file is imported, since some read the environment at the top
const leaveSandbox = enterSandbox();
afterAll(leaveSandbox);

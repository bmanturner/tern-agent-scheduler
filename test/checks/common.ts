// Shared by the static checks run by test/checks/main.ts.
import { join } from "path";

export const root = join(import.meta.dir, "..", "..");

// Each problem is one line that starts with `file:line`. `skip` says why the check couldn't run.
export type Result = { problems: string[]; skip?: string };

export const NO_TERN = "needs the `tern` command, which is not on PATH";

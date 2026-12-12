import { createContext } from "react";
import type { AiSelectionDraft } from "@/lib/aiSelection";

// Search, history and both favorite views share the same result toolbar.
export const SelectionContext = createContext<((draft: AiSelectionDraft) => void) | null>(null);

import { apiFetch } from "./api";

export type ChatScope =
  | { mode: "folder"; folder_id: string }
  | { mode: "all" };

export async function getChatHistory(
  getToken: () => Promise<string | null>,
): Promise<{
  messages: Array<Record<string, unknown>>;
  active_conversation_id: string | null;
  active_scope: ChatScope | null;
}> {
  return apiFetch<{
    messages: Array<Record<string, unknown>>;
    active_conversation_id: string | null;
    active_scope: ChatScope | null;
  }>(
    "/api/chat/history",
    getToken,
  );
}

export function setChatScope(
  scope: ChatScope,
  getToken: () => Promise<string | null>,
): Promise<{ scope: ChatScope; conversation_id: string }> {
  return apiFetch("/api/chat/scope", getToken, { method: "POST", body: scope });
}

export async function saveChatHistory(
  messages: Array<Record<string, unknown>>,
  getToken: () => Promise<string | null>,
): Promise<void> {
  await apiFetch<void>("/api/chat/history", getToken, {
    method: "PUT",
    body: { messages },
  });
}

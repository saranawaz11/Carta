"use client";

import { useAuth, useUser } from "@clerk/nextjs";
import { Fraunces } from "next/font/google";
import Link from "next/link";
import { useEffect, useRef, useState } from "react";
import useSWR, { useSWRConfig } from "swr";
import { unstable_serialize } from "swr/infinite";
import { ArrowUp, ArrowUpRight, FileText, Loader2, Sparkles } from "lucide-react";

import { ActionCard, FolderActionCard, type FolderAction, type PendingAction } from "@/components/action-card";
import { Button } from "@/components/ui/button";
import { DeleteConfirmModal } from "@/components/delete-confirm-modal";
import { Markdown } from "@/components/markdown";
import { TitleConfirmModal } from "@/components/title-confirm-modal";
import { apiFetch } from "@/lib/api";
import { getChatHistory, saveChatHistory, setChatScope, type ChatScope } from "@/lib/chat-history";
import { folderNotesPageSize, foldersKey, listFolders } from "@/lib/folders";
import { invalidateNotes } from "@/lib/notes";
import { suggestTitle } from "@/lib/title-suggestion";

const display = Fraunces({ subsets: ["latin"], display: "swap" });

type Source = { note_id: string; title: string };
type CreatedNote = { note_id: string; title: string };
type ScopeRequest = ChatScope | { mode: "inherit"; conversation_id: string };
type FolderActionResult = {
  proposal_id: string;
  executed: boolean;
  message: string;
  folder_ids: string[];
  note_ids: string[];
};
type Message = {
  role: "user" | "assistant";
  content: string;
  sources?: Source[];
  created_note?: CreatedNote;
  pending_action?: PendingAction | null;
  scope?: ChatScope | null;
  conversation_id?: string | null;
  folder_action?: FolderAction | null;
};
type ChatDone = {
  answer: string;
  sources: Source[];
  pending_action: PendingAction | null;
  created_note: CreatedNote | null;
  resolved?: { decision: string; executed: boolean; message: string } | null;
  scope?: ChatScope | null;
  conversation_id?: string | null;
  folder_action?: FolderAction | null;
  folder_result?: FolderActionResult | null;
};
type StreamEvent =
  | { token: string; scope?: ChatScope; conversation_id?: string }
  | { error: string }
  | { done: ChatDone };
type ConfirmResponse = {
  message: string;
  note: { id: string; title: string };
};

function AssistantAvatar() {
  return (
    <span className="flex size-8 shrink-0 items-center justify-center rounded-full bg-button text-white shadow-sm">
      <Sparkles size={16} />
    </span>
  );
}

function UserAvatar({ imageUrl, name }: { imageUrl?: string; name?: string | null }) {
  return imageUrl ? (
    // eslint-disable-next-line @next/next/no-img-element
    <img src={imageUrl} alt="" className="size-8 shrink-0 rounded-full object-cover" />
  ) : (
    <span className="flex size-8 shrink-0 items-center justify-center rounded-full bg-tint text-xs font-semibold text-brand ring-1 ring-line-strong">
      {name?.[0]?.toUpperCase() ?? "U"}
    </span>
  );
}

function TypingDots() {
  return (
    <span className="flex items-center gap-1 py-1" role="status">
      <span className="sr-only">Thinking...</span>
      {[0, 1, 2].map((i) => (
        <span
          key={i}
          style={{ animationDelay: `${i * 150}ms` }}
          className="size-1.5 animate-bounce rounded-full bg-brand/70"
        />
      ))}
    </span>
  );
}

export default function AskPage() {
  const { getToken } = useAuth();
  const { user } = useUser();
  const { mutate } = useSWRConfig();
  const { data: folders, error: foldersError } = useSWR(foldersKey, () => listFolders(getToken));
  const [messages, setMessages] = useState<Message[]>([]);
  const [input, setInput] = useState("");
  const [loading, setLoading] = useState(false);
  const [confirmingIndex, setConfirmingIndex] = useState<number | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [regenerating, setRegenerating] = useState(false);
  const [historyLoaded, setHistoryLoaded] = useState(false);
  const [activeScope, setActiveScope] = useState<ChatScope | null>(null);
  const [activeConversationId, setActiveConversationId] = useState<string | null>(null);
  const [changingScope, setChangingScope] = useState(false);
  const endRef = useRef<HTMLDivElement>(null);
  const scopeRef = useRef<ScopeRequest | null>(null);

  // Restore the Ask thread from Redis so it survives route changes.
  useEffect(() => {
    let cancelled = false;
    getChatHistory(getToken)
      .then(async ({ messages: history, active_conversation_id, active_scope }) => {
        if (cancelled) return;
        if (history.length > 0) {
          const restored = history as Message[];
          setMessages(restored);
          const lastScope = [...restored].reverse().find(
            (message) => message.conversation_id,
          );
          if (!active_conversation_id && lastScope?.conversation_id) {
            scopeRef.current = {
              mode: "inherit",
              conversation_id: lastScope.conversation_id,
            };
            setActiveConversationId(lastScope.conversation_id);
            setActiveScope(lastScope.scope ?? null);
          }
        }
        if (active_conversation_id) {
          scopeRef.current = {
            mode: "inherit",
            conversation_id: active_conversation_id,
          };
          setActiveConversationId(active_conversation_id);
          setActiveScope(active_scope);
        }
        const url = new URL(window.location.href);
        const folderId = url.searchParams.get("folder");
        if (folderId) {
          const result = await setChatScope({ mode: "folder", folder_id: folderId }, getToken);
          if (cancelled) return;
          scopeRef.current = { mode: "inherit", conversation_id: result.conversation_id };
          setActiveConversationId(result.conversation_id);
          setActiveScope(result.scope);
          url.searchParams.delete("folder");
          window.history.replaceState(window.history.state, "", url);
        }
        setHistoryLoaded(true);
      })
      .catch((cause) => {
        console.error("Failed to load chat history:", cause);
        if (!cancelled) setError(cause instanceof Error ? `Could not load the conversation: ${cause.message}` : "Could not load the conversation. Please reload.");
      });
    return () => {
      cancelled = true;
    };
  }, [getToken]);

  // Persist the thread after each settled change. Waiting for loading to finish
  // avoids saving a half-streamed answer.
  useEffect(() => {
    if (!historyLoaded || loading) return;
    const timer = setTimeout(() => {
      saveChatHistory(messages, getToken).catch((cause) => {
        console.error("Failed to save chat history:", cause);
      });
    }, 500);
    return () => clearTimeout(timer);
  }, [messages, getToken, historyLoaded, loading]);

  // Keep the latest message in view while streaming
  useEffect(() => {
    if (messages.length === 0) return;
    endRef.current?.scrollIntoView({
      behavior: loading ? "auto" : "smooth",
      block: "end",
    });
  }, [messages, loading]);

  async function clearScope() {
    if (changingScope || loading || confirmingIndex !== null) return;
    setChangingScope(true);
    setError(null);
    try {
      const result = await setChatScope({ mode: "all" }, getToken);
      scopeRef.current = { mode: "inherit", conversation_id: result.conversation_id };
      setActiveConversationId(result.conversation_id);
      setActiveScope(result.scope);
    } catch (cause) {
      setError(cause instanceof Error ? cause.message : "Could not clear the folder scope.");
    } finally {
      setChangingScope(false);
    }
  }

  async function handleSend() {
    const question = input.trim();
    if (!question || loading || changingScope || confirmingIndex !== null) return;
    if (!historyLoaded) {
      setError("The conversation is not loaded. Please reload and try again.");
      return;
    }
    const pendingAction =
      [...messages].reverse().find((message) => {
        if (!message.pending_action) return false;
        if (scopeRef.current?.mode === "folder") return false;
        if (scopeRef.current?.mode === "inherit") {
          return message.conversation_id === scopeRef.current.conversation_id;
        }
        return true;
      })?.pending_action ?? null;
    const pendingFolderAction =
      [...messages].reverse().find((message) => {
        if (!message.folder_action) return false;
        if (scopeRef.current?.mode === "folder") return false;
        if (scopeRef.current?.mode === "inherit") {
          return message.conversation_id === scopeRef.current.conversation_id;
        }
        return true;
      })?.folder_action ?? null;
    const history = messages
      .filter((message) => message.content.trim())
      .slice(-6)
      .map(({ role, content }) => ({ role, content }));
    const assistantIndex = messages.length + 1;
    setMessages([
      ...messages,
      { role: "user", content: question },
      { role: "assistant", content: "" },
    ]);
    setInput("");
    setError(null);
    setLoading(true);
    const updateAssistant = (update: (message: Message) => Message) => {
      setMessages((current) =>
        current.map((message, index) =>
          index === assistantIndex ? update(message) : message,
        ),
      );
    };

    try {
      const token = await getToken();
      const headers: Record<string, string> = {
        "Content-Type": "application/json",
      };
      if (token) headers.Authorization = `Bearer ${token}`;
      const response = await fetch(
        `${process.env.NEXT_PUBLIC_API_URL}/api/chat`,
        {
          method: "POST",
          headers,
          body: JSON.stringify({
            question,
            history,
            pending_action: pendingAction,
            pending_folder_action_id: pendingFolderAction?.id ?? null,
            scope: scopeRef.current,
          }),
        },
      );
      if (!response.ok) {
        const detail = await response.text();
        throw new Error(
          `Request failed: ${response.status}${detail ? ` - ${detail}` : ""}`,
        );
      }
      if (!response.body) throw new Error("The chat response has no stream");

      const reader = response.body.getReader();
      const decoder = new TextDecoder();
      let buffer = "";
      let receivedDone = false;

      async function processLine(line: string) {
        if (!line.trim()) return;
        const event = JSON.parse(line) as StreamEvent;
        if ("token" in event) {
          if (event.conversation_id) {
            scopeRef.current = {
              mode: "inherit",
              conversation_id: event.conversation_id,
            };
            setActiveConversationId(event.conversation_id);
            if (event.scope) setActiveScope(event.scope);
          }
          updateAssistant((message) => ({
            ...message,
            content: message.content + event.token,
            scope: event.scope ?? message.scope,
            conversation_id: event.conversation_id ?? message.conversation_id,
          }));
          return;
        }
        if ("error" in event) throw new Error(event.error);
        receivedDone = true;
        if (event.done.conversation_id) {
          scopeRef.current = {
            mode: "inherit",
            conversation_id: event.done.conversation_id,
          };
          setActiveConversationId(event.done.conversation_id);
          setActiveScope(event.done.scope ?? null);
        } else {
          scopeRef.current = null;
          setActiveConversationId(null);
          setActiveScope(null);
        }
        const { resolved } = event.done;
        const clearOld =
          Boolean(resolved) ||
          event.done.pending_action !== null ||
          Boolean(event.done.folder_action || event.done.folder_result);
        setMessages((current) =>
          clearOld
            ? current.map((message, index) =>
                index === assistantIndex
                  ? message
                  : { ...message, pending_action: null, folder_action: null },
              )
            : current,
        );
        updateAssistant((message) => ({
          ...message,
          content: event.done.answer,
          sources: event.done.sources,
          created_note: event.done.created_note ?? undefined,
          pending_action: event.done.pending_action,
          folder_action: event.done.folder_action,
          scope: event.done.scope,
          conversation_id: event.done.conversation_id,
        }));
        if (event.done.created_note || resolved?.executed) {
          await invalidateNotes(mutate);
        }
        if (event.done.folder_result?.executed) {
          await Promise.all([
            invalidateNotes(mutate),
            mutate((key) => typeof key === "string" && key.startsWith("/api/folders")),
            ...event.done.folder_result.folder_ids.map((folderId) =>
              mutate(unstable_serialize(
                () => `/api/folders/${folderId}/notes?limit=${folderNotesPageSize}&offset=0`,
              )),
            ),
          ]);
        }
      }

      while (true) {
        const { done, value } = await reader.read();
        buffer += decoder.decode(value, { stream: !done });
        let newline = buffer.indexOf("\n");
        while (newline !== -1) {
          await processLine(buffer.slice(0, newline));
          buffer = buffer.slice(newline + 1);
          newline = buffer.indexOf("\n");
        }
        if (done) break;
      }
      if (buffer.trim()) await processLine(buffer);
      if (!receivedDone) throw new Error("The chat stream ended before completion");
    } catch (cause) {
      setError(cause instanceof Error ? cause.message : "Unable to get an answer");
    } finally {
      setLoading(false);
    }
  }

  async function refreshFolderAction(folderIds: string[]) {
    await Promise.all([
      invalidateNotes(mutate),
      mutate((key) => typeof key === "string" && key.startsWith("/api/folders")),
      ...folderIds.map((folderId) => mutate(unstable_serialize(
        () => `/api/folders/${folderId}/notes?limit=${folderNotesPageSize}&offset=0`,
      ))),
    ]);
  }

  async function resolveFolderAction(action: FolderAction, messageIndex: number, decision: "confirm" | "cancel") {
    if (confirmingIndex !== null || loading || changingScope) return;
    setConfirmingIndex(messageIndex);
    setError(null);
    try {
      const result = await apiFetch<FolderActionResult>(`/api/chat/folder-actions/${action.id}/${decision}`, getToken, { method: "POST" });
      setMessages((current) => [
        ...current.map((message, index) => index === messageIndex ? { ...message, folder_action: null } : message),
        { role: "assistant", content: result.message },
      ]);
      if (result.executed) {
        try {
          await refreshFolderAction(result.folder_ids);
        } catch {
          setError("The folder action completed, but refresh failed. Reload to see the result.");
        }
      }
    } catch (cause) {
      if (decision === "confirm") {
        setMessages((current) => current.map((message, index) => index === messageIndex ? { ...message, folder_action: null } : message));
        try {
          await refreshFolderAction(action.folder_ids);
        } catch {
          setError("The action could not be confirmed and refresh failed. Reload before trying again.");
          return;
        }
      }
      const detail = cause instanceof Error ? cause.message : "Could not resolve the folder action.";
      setError(decision === "confirm"
        ? `${detail} Check the refreshed state before requesting the action again.`
        : detail);
    } finally {
      setConfirmingIndex(null);
    }
  }

  async function confirmAction(action: PendingAction, messageIndex: number) {
    if (confirmingIndex !== null) return;
    setConfirmingIndex(messageIndex);
    try {
      const result = await apiFetch<ConfirmResponse>("/api/chat/confirm", getToken, {
        method: "POST",
        body: {
          action: action.action,
          note_id: action.note_id,
          expected_updated_at: action.expected_updated_at,
          changes: action.changes,
        },
      });
      await invalidateNotes(mutate);
      setMessages((current) => [
        ...current.map((message, index) =>
          index === messageIndex
            ? { ...message, pending_action: null }
            : message,
        ),
        {
          role: "assistant",
          content: result.message,
          created_note:
            action.action === "delete"
              ? undefined
              : {
                  note_id: result.note.id,
                  title: result.note.title || "Untitled",
                },
        },
      ]);
    } catch (cause) {
      setMessages((current) => [
        ...current,
        {
          role: "assistant",
          content:
            cause instanceof Error
              ? `Unable to confirm action: ${cause.message}`
              : "Unable to confirm action",
        },
      ]);
    } finally {
      setConfirmingIndex(null);
    }
  }

  function isModalAction(action: PendingAction) {
    return action.action !== "archive";
  }

  function clearPendingAction(messageIndex: number) {
    setMessages((current) =>
      current.map((item, itemIndex) =>
        itemIndex === messageIndex ? { ...item, pending_action: null } : item,
      ),
    );
  }

  async function regenerateTitle(action: PendingAction, messageIndex: number) {
    if (regenerating) return;
    setRegenerating(true);
    try {
      const title = await suggestTitle(
        action.changes.content ?? "",
        action.changes.title ?? null,
        getToken,
      );
      setMessages((current) =>
        current.map((item, itemIndex) =>
          itemIndex === messageIndex && item.pending_action
            ? {
                ...item,
                pending_action: {
                  ...item.pending_action,
                  changes: { ...item.pending_action.changes, title },
                },
              }
            : item,
        ),
      );
    } catch (cause) {
      setError(cause instanceof Error ? cause.message : "Unable to regenerate the title");
    } finally {
      setRegenerating(false);
    }
  }

  const modalIndex = messages.reduce<number | null>(
    (found, message, index) =>
      historyLoaded && (message.conversation_id ?? null) === activeConversationId && message.pending_action && isModalAction(message.pending_action) ? index : found,
    null,
  );
  const modalAction = modalIndex !== null ? messages[modalIndex].pending_action ?? null : null;

  return (
    <div className="relative mx-auto flex min-h-[calc(100dvh-9rem)] w-full max-w-3xl flex-col md:min-h-full">

      {/* Header */}
      <header className="mb-8 flex flex-col gap-3 motion-safe:animate-fade-up">
        <span className="inline-flex w-fit items-center gap-2 rounded-full bg-tint px-3 py-1 text-[11px] font-semibold uppercase tracking-[0.12em] text-brand">
          <Sparkles size={12} />
          Grounded in your notes
        </span>
        <h1 className={`${display.className} text-4xl font-semibold tracking-tight text-ink sm:text-5xl`}>
          Ask Carta AI
        </h1>
        <p className="max-w-xl text-sm leading-relaxed text-gray-600 sm:text-base">
          Ask questions about your notes, uncover connections between them, or
          have the assistant create and update notes for you.
        </p>
        {historyLoaded && (
          <div className="flex flex-wrap items-center gap-2 text-sm" role="status">
            <span className="rounded-full border border-line-strong bg-panel px-3 py-1.5 text-gray-600">
              {activeScope?.mode === "folder"
                ? `Folder: ${folders?.find((folder) => folder.id === activeScope.folder_id)?.name ?? (foldersError ? "Unable to load folder name" : folders ? "Unavailable folder" : "Loading...")}`
                : activeConversationId && !activeScope ? "Scope unavailable" : "All notes"}
            </span>
            {(activeScope?.mode === "folder" || (activeConversationId && !activeScope)) && (
              <Button type="button" variant="outline" size="sm" disabled={loading || changingScope || confirmingIndex !== null} onClick={() => void clearScope()} className="rounded-full border-line-strong bg-panel text-ink hover:bg-tint">
                {changingScope ? "Clearing..." : "Clear folder scope"}
              </Button>
            )}
          </div>
        )}
      </header>

      {/* Conversation */}
      <div className="flex-1">
        {messages.length === 0 ? (
          <div className="flex flex-col items-center gap-3 rounded-2xl border border-dashed border-line-strong py-14 text-center motion-safe:animate-fade-up">
            <span className="flex size-12 items-center justify-center rounded-full bg-tint text-brand">
              <Sparkles size={22} />
            </span>
            <p className="text-sm text-gray-500">Start a conversation by asking about your notes.</p>
          </div>
        ) : (
          <ul className="flex flex-col gap-6">
            {messages.map((message, index) => {
              const isLast = index === messages.length - 1;
              const thinking =
                loading && isLast && message.role === "assistant" && !message.content;

              if (message.role === "user") {
                return (
                  <li key={index} className="flex items-start justify-end gap-3 motion-safe:animate-fade-up">
                    <p className="max-w-[85%] whitespace-pre-wrap break-words rounded-2xl rounded-tr-md bg-button px-4 py-3 text-sm leading-relaxed text-white shadow-sm">
                      {message.content}
                    </p>
                    <UserAvatar imageUrl={user?.imageUrl} name={user?.firstName} />
                  </li>
                );
              }

              return (
                <li key={index} className="flex items-start gap-3 motion-safe:animate-fade-up">
                  <AssistantAvatar />
                  <div className="flex min-w-0 flex-1 flex-col gap-4">
                    {(message.content || thinking) && (
                      <div className="rounded-2xl rounded-tl-md border border-line bg-panel px-5 py-4 shadow-sm">
                        {thinking ? (
                          <TypingDots />
                        ) : (
                          <Markdown>{message.content}</Markdown>
                        )}
                      </div>
                    )}

                    {message.sources && message.sources.length > 0 && (
                      <div className="flex flex-col gap-2">
                        <p className="text-[11px] font-semibold uppercase tracking-[0.12em] text-gray-500">
                          Drawn from {message.sources.length}{" "}
                          {message.sources.length === 1 ? "note" : "notes"}
                        </p>
                        <ul className="grid gap-2 sm:grid-cols-2 lg:grid-cols-3">
                          {message.sources.map((source) => (
                            <li key={source.note_id} className="min-w-0">
                              <Link
                                href={`/notes/${source.note_id}`}
                                className="group/source flex min-w-0 items-center gap-3 rounded-xl border border-line bg-panel p-3
                                  transition-[transform,border-color,box-shadow] duration-200
                                  hover:-translate-y-0.5 hover:border-line-strong hover:shadow-md hover:shadow-black/5 dark:hover:shadow-black/30"
                              >
                                <span className="flex size-8 shrink-0 items-center justify-center rounded-lg bg-tint text-brand">
                                  <FileText size={16} />
                                </span>
                                <span className="min-w-0 flex-1 truncate text-sm font-medium text-ink transition-colors group-hover/source:text-brand">
                                  {source.title || "Untitled"}
                                </span>
                                <ArrowUpRight
                                  size={14}
                                  className="shrink-0 text-gray-400 transition-colors group-hover/source:text-brand"
                                />
                              </Link>
                            </li>
                          ))}
                        </ul>
                      </div>
                    )}

                    {message.created_note && (
                      <Link
                        href={`/notes/${message.created_note.note_id}`}
                        className="group/created flex min-w-0 items-center gap-3 rounded-xl border border-line-strong bg-tint p-3
                          transition-[transform,border-color,box-shadow] duration-200
                          hover:-translate-y-0.5 hover:shadow-md hover:shadow-black/5 dark:hover:shadow-black/30"
                      >
                        <span className="flex size-8 shrink-0 items-center justify-center rounded-lg bg-panel text-brand">
                          <FileText size={16} />
                        </span>
                        <span className="flex min-w-0 flex-1 flex-col">
                          <span className="truncate text-sm font-medium text-ink">
                            {message.created_note.title}
                          </span>
                          <span className="text-xs text-gray-500">Open note</span>
                        </span>
                        <ArrowUpRight
                          size={14}
                          className="shrink-0 text-brand transition-transform duration-200 group-hover/created:-translate-y-0.5 group-hover/created:translate-x-0.5"
                        />
                      </Link>
                    )}

                    {(message.conversation_id ?? null) === activeConversationId && message.pending_action && !isModalAction(message.pending_action) && (
                      <ActionCard
                        action={message.pending_action}
                        disabled={!historyLoaded || confirmingIndex !== null || loading || changingScope}
                        confirming={confirmingIndex === index}
                        onConfirm={() => void confirmAction(message.pending_action!, index)}
                        onCancel={() =>
                          setMessages((current) =>
                            current.map((item, itemIndex) =>
                              itemIndex === index ? { ...item, pending_action: null } : item,
                            ),
                          )
                        }
                      />
                    )}
                    {(message.conversation_id ?? null) === activeConversationId && message.folder_action && (
                      <FolderActionCard
                        action={message.folder_action}
                        disabled={!historyLoaded || confirmingIndex !== null || loading || changingScope}
                        confirming={confirmingIndex === index}
                        onConfirm={() => void resolveFolderAction(message.folder_action!, index, "confirm")}
                        onCancel={() => void resolveFolderAction(message.folder_action!, index, "cancel")}
                      />
                    )}
                  </div>
                </li>
              );
            })}
          </ul>
        )}
        <div ref={endRef} className="scroll-mb-36" />
      </div>

      {/* Composer */}
      <div className="sticky bottom-0 -mb-4 mt-6 bg-gradient-to-t from-page via-page/95 to-transparent pb-4 pt-6 sm:-mb-6 sm:pb-6">
        {error && (
          <p
            role="alert"
            className="mb-3 rounded-xl border border-line-strong bg-tint px-4 py-2.5 text-sm text-brand motion-safe:animate-fade-up"
          >
            {error}
          </p>
        )}
        <form
          onSubmit={(event) => {
            event.preventDefault();
            void handleSend();
          }}
          className="flex items-center gap-2 rounded-full border border-line bg-panel p-1.5 pl-5 shadow-lg shadow-black/5 dark:shadow-black/40
            transition-[border-color,box-shadow] duration-200 focus-within:border-brand/50 focus-within:ring-4 focus-within:ring-brand/15"
        >
          <input
            value={input}
            onChange={(event) => setInput(event.target.value)}
            placeholder="Ask about your notes"
            aria-label="Ask about your notes"
            className="h-10 min-w-0 flex-1 bg-transparent text-sm text-ink outline-none placeholder:text-gray-400"
          />
          <button
            type="submit"
            disabled={loading || changingScope || confirmingIndex !== null || !input.trim()}
            aria-label="Send"
            className="flex size-10 shrink-0 items-center justify-center rounded-full bg-button text-white
              transition-[transform,background-color,opacity] duration-200
              hover:bg-button-hover active:scale-95 disabled:cursor-not-allowed disabled:opacity-50"
          >
            {loading ? <Loader2 size={18} className="animate-spin" /> : <ArrowUp size={18} />}
          </button>
        </form>
      </div>

      {modalAction && modalIndex !== null && modalAction.action === "delete" && (
        <DeleteConfirmModal
          isOpen
          noteTitle={modalAction.note_title}
          isDeleting={confirmingIndex === modalIndex}
          onConfirm={() => void confirmAction(modalAction, modalIndex)}
          onDismiss={() => clearPendingAction(modalIndex)}
        />
      )}

      {modalAction && modalIndex !== null && modalAction.action === "update" && (
        <TitleConfirmModal
          isOpen
          currentTitle={modalAction.note_title}
          suggestedTitle={modalAction.changes.title ?? ""}
          content={modalAction.changes.content ?? ""}
          isRegenerating={regenerating}
          isConfirming={confirmingIndex === modalIndex}
          onConfirm={() => void confirmAction(modalAction, modalIndex)}
          onRegenerate={() => void regenerateTitle(modalAction, modalIndex)}
          onDismiss={() => clearPendingAction(modalIndex)}
        />
      )}
    </div>
  );
}
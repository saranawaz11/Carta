"use client";

import Link from "next/link";
import { Fraunces } from "next/font/google";
import { useRouter, useSearchParams } from "next/navigation";
import { useAuth } from "@clerk/nextjs";
import { useSWRConfig } from "swr";
import { unstable_serialize } from "swr/infinite";
import {
  type DragEvent,
  type ReactNode,
  useCallback,
  useEffect,
  useId,
  useLayoutEffect,
  useMemo,
  useState,
} from "react";
import { AnimatePresence, motion, useReducedMotion } from "framer-motion";
import {
  Archive,
  Check,
  ChevronDown,
  FileText,
  FolderMinus,
  LayoutGrid,
  List,
  Loader2,
  PenLine,
  Pin,
  Sparkles,
  RotateCcw,
  Trash2,
} from "lucide-react";

import { Button } from "@/components/ui/button";
import { Dialog, DialogContent, DialogDescription, DialogFooter, DialogHeader, DialogTitle } from "@/components/ui/dialog";
import { Note, NoteStatus, useNoteActions, useNotes } from "@/lib/notes";
import { FolderRemovalRefreshError, folderNotesPageSize, foldersKey, removeFolderNotes, useFolderNotes, noteDragMime } from "@/lib/folders";
import { useDismiss } from "@/lib/use-dismiss";

const display = Fraunces({ subsets: ["latin"], display: "swap", axes: ["opsz"] });
const ease = [0.22, 1, 0.36, 1] as const;
const VIEW_KEY = "notes-view";

const useIsoLayoutEffect = typeof window !== "undefined" ? useLayoutEffect : useEffect;

const META: Record<NoteStatus, { title: string; description: string }> = {
  active: {
    title: "Your notes",
    description: "Your evolving archive of thoughts, ideas and drafts, all gathered in one place.",
  },
  archived: {
    title: "Archive",
    description: "Notes you've set aside, kept safe and out of the way until you need them again.",
  },
  deleted: {
    title: "Trash",
    description: "Deleted notes wait here. Restore the ones you miss, or remove the rest for good.",
  },
};

type View = "grid" | "list";
type Sort = "updated-desc" | "updated-asc" | "title";
type Filter = "all" | "pinned";

const SORTS: { value: Sort; label: string }[] = [
  { value: "updated-desc", label: "Last updated ↓" },
  { value: "updated-asc", label: "Oldest updated ↑" },
  { value: "title", label: "Title A–Z" },
];

/* ---------- Note details ----------
 * Pin, collection and dates are read if your Note has them (common field names are checked).
 * Anything missing is simply left out of the UI. */
type Extras = {
  pinned?: boolean;
  isPinned?: boolean;
  collection?: string | null;
  folder?: string | null;
  updatedAt?: string | number | Date | null;
  updated_at?: string | number | Date | null;
  createdAt?: string | number | Date | null;
  created_at?: string | number | Date | null;
};

function toDate(value: unknown): Date | null {
  if (value === null || value === undefined) return null;
  const d = new Date(value as string | number | Date);
  return Number.isNaN(d.getTime()) ? null : d;
}

function details(note: Note) {
  const x = note as Note & Extras;
  const words = (note.content ?? "").trim().split(/\s+/).filter(Boolean).length;
  return {
    hasPinField: "pinned" in x || "isPinned" in x,
    pinned: Boolean(x.pinned ?? x.isPinned),
    collection: x.collection ?? x.folder ?? null,
    updated: toDate(x.updatedAt ?? x.updated_at ?? x.createdAt ?? x.created_at),
    words,
  };
}

function stamp(d: Date) {
  const time = d.toLocaleTimeString([], { hour: "numeric", minute: "2-digit" }).toLowerCase();
  const day = new Date(d);
  day.setHours(0, 0, 0, 0);
  const today = new Date();
  today.setHours(0, 0, 0, 0);
  const diff = Math.round((today.getTime() - day.getTime()) / 86_400_000);
  if (diff === 0) return `Today, ${time}`;
  if (diff === 1) return `Yesterday, ${time}`;
  const sameYear = d.getFullYear() === new Date().getFullYear();
  const date = d.toLocaleDateString([], sameYear ? { day: "numeric", month: "short" } : { day: "numeric", month: "short", year: "numeric" });
  return `${date}, ${time}`;
}

function sortNotes(notes: Note[], sort: Sort, floatPinned: boolean) {
  const copy = [...notes];
  const title = (n: Note) => n.title.trim() || "Untitled";
  if (sort === "title") copy.sort((a, b) => title(a).localeCompare(title(b)));
  else {
    const dir = sort === "updated-desc" ? -1 : 1;
    copy.sort((a, b) => ((details(a).updated?.getTime() ?? 0) - (details(b).updated?.getTime() ?? 0)) * dir);
  }
  if (floatPinned) copy.sort((a, b) => Number(details(b).pinned) - Number(details(a).pinned));
  return copy;
}

/* ---------- Pieces ---------- */

/* Hover actions shared by grid cards and list rows.
 * Active notes can be archived; archived and trashed notes can be restored.
 * Delete moves a note to Trash, or removes it for good when it is already in Trash. */
function NoteQuickActions({
  note,
  status,
  className = "",
  revealOnHover = true,
}: {
  note: Note;
  status: NoteStatus;
  className?: string;
  revealOnHover?: boolean;
}) {
  const { archiveNote, restoreNote, deleteNote, purgeNote } = useNoteActions();
  const [pending, setPending] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const label = note.title.trim() || "Untitled";
  const inTrash = status === "deleted";

  async function run(action: (note: Note) => Promise<unknown>) {
    setPending(true);
    setError(null);
    try {
      await action(note);
    } catch (cause) {
      setError(cause instanceof Error ? cause.message : "Unable to update note");
    } finally {
      setPending(false);
    }
  }

  const button =
    "flex size-8 items-center justify-center rounded-lg text-gray-600 transition-colors duration-150 hover:bg-tint hover:text-brand focus-visible:ring-2 focus-visible:ring-red-300 outline-none disabled:opacity-50";
  const visibility =
    error || !revealOnHover
      ? "opacity-100"
      : "opacity-100 md:opacity-0 md:group-hover:opacity-100 md:group-focus-within:opacity-100";

  return (
    <div className={`flex items-center gap-1 transition-opacity duration-200 ${visibility} ${className}`}>
      {error && (
        <span role="alert" className="px-1 text-[11px] text-red-700 dark:text-brand">
          {error}
        </span>
      )}
      {status === "active" ? (
        <button
          type="button"
          title="Archive"
          aria-label={`Archive ${label}`}
          disabled={pending}
          onClick={() => void run(archiveNote)}
          className={button}
        >
          <Archive size={15} />
        </button>
      ) : (
        <button
          type="button"
          title="Restore"
          aria-label={`Restore ${label}`}
          disabled={pending}
          onClick={() => void run(restoreNote)}
          className={button}
        >
          <RotateCcw size={15} />
        </button>
      )}
      <button
        type="button"
        title={inTrash ? "Delete permanently" : "Delete"}
        aria-label={`${inTrash ? "Delete permanently" : "Delete"} ${label}`}
        disabled={pending}
        onClick={() => void run(inTrash ? purgeNote : deleteNote)}
        className={`${button} hover:bg-red-50 hover:text-red-700 dark:hover:text-brand`}
      >
        <Trash2 size={15} />
      </button>
    </div>
  );
}

function SortMenu({ sort, onChange }: { sort: Sort; onChange: (s: Sort) => void }) {
  const [open, setOpen] = useState(false);
  const close = useCallback(() => setOpen(false), []);
  const ref = useDismiss(open, close);
  const current = SORTS.find((s) => s.value === sort) ?? SORTS[0];

  return (
    <div ref={ref} className="relative">
      <button
        type="button"
        aria-haspopup="menu"
        aria-expanded={open}
        onClick={() => setOpen((v) => !v)}
        className="inline-flex items-center gap-1 text-gray-600 transition-colors duration-200 hover:text-ink"
      >
        {current.label}
        <ChevronDown size={12} className={`transition-transform duration-200 ${open ? "rotate-180" : ""}`} />
      </button>
      <AnimatePresence>
        {open && (
          <motion.div
            role="menu"
            initial={{ opacity: 0, y: -4, scale: 0.97 }}
            animate={{ opacity: 1, y: 0, scale: 1 }}
            exit={{ opacity: 0, y: -4, scale: 0.97 }}
            transition={{ duration: 0.15, ease }}
            className="absolute left-0 top-full z-20 mt-2 w-44 origin-top-left rounded-xl border border-line-strong bg-panel p-1.5 shadow-2xl shadow-black/20"
          >
            {SORTS.map((s) => (
              <button
                key={s.value}
                type="button"
                role="menuitemradio"
                aria-checked={s.value === sort}
                onClick={() => {
                  onChange(s.value);
                  setOpen(false);
                }}
                className={`flex w-full items-center justify-between rounded-lg px-2.5 py-2 text-left text-xs outline-none transition-colors duration-150 focus-visible:ring-2 focus-visible:ring-red-300 ${
                  s.value === sort ? "bg-tint text-ink" : "text-gray-700 hover:bg-tint/60"
                }`}
              >
                {s.label}
                {s.value === sort && <Check size={12} className="text-brand" />}
              </button>
            ))}
          </motion.div>
        )}
      </AnimatePresence>
    </div>
  );
}

function ViewToggle({ view, onChange }: { view: View; onChange: (v: View) => void }) {
  const pill = useId();
  const options = [
    { value: "grid" as const, label: "Gallery", icon: LayoutGrid },
    { value: "list" as const, label: "List", icon: List },
  ];
  return (
    <div
      role="radiogroup"
      aria-label="Layout"
      className="inline-flex items-center rounded-full border border-line-strong bg-panel/60 p-1"
    >
      {options.map(({ value, label, icon: Icon }) => {
        const active = view === value;
        return (
          <button
            key={value}
            type="button"
            role="radio"
            aria-checked={active}
            onClick={() => onChange(value)}
            className={`relative inline-flex h-8 items-center gap-1.5 rounded-full px-3.5 text-xs font-medium transition-colors duration-200 ${
              active ? "text-brand" : "text-gray-600 hover:text-ink"
            }`}
          >
            {active && (
              <motion.span
                layoutId={pill}
                transition={{ type: "spring", stiffness: 420, damping: 34 }}
                className="absolute inset-0 rounded-full bg-tint"
              />
            )}
            <Icon size={14} className="relative" />
            <span className="relative">{label}</span>
          </button>
        );
      })}
    </div>
  );
}

function FilterTab({ active, onClick, children }: { active: boolean; onClick: () => void; children: ReactNode }) {
  return (
    <button
      type="button"
      onClick={onClick}
      aria-pressed={active}
      className={`transition-colors duration-200 ${active ? "font-medium text-brand" : "text-gray-600 hover:text-ink"}`}
    >
      {children}
    </button>
  );
}

function SkeletonGrid() {
  return (
    <div className="grid gap-4 sm:grid-cols-2 xl:grid-cols-3" aria-hidden="true">
      {Array.from({ length: 6 }).map((_, i) => (
        <div key={i} className="h-36 animate-pulse rounded-2xl bg-chrome" />
      ))}
    </div>
  );
}

function noteDragProps(note: Note, status: NoteStatus) {
  if (status === "deleted" || note.deleted_at) return {};
  return {
    draggable: true,
    onDragStart: (e: DragEvent<HTMLLIElement>) => {
      e.dataTransfer.setData(noteDragMime, note.id);
      e.dataTransfer.effectAllowed = "move";
    },
  };
}

type SelectionControls = {
  selected: Set<string>;
  toggle: (note: Note) => void;
};

function NoteCheckbox({ note, selection }: { note: Note; selection: SelectionControls }) {
  return (
    <input
      type="checkbox"
      aria-label={`Select ${note.title.trim() || "Untitled"}`}
      checked={selection.selected.has(note.id)}
      onChange={() => selection.toggle(note)}
      className="size-5 shrink-0 accent-brand"
    />
  );
}

function GridView({ notes, status, selection }: { notes: Note[]; status: NoteStatus; selection?: SelectionControls }) {
  return (
    <ul className="grid gap-4 sm:grid-cols-2 xl:grid-cols-3">
      {notes.map((note, index) => {
        const d = details(note);
        return (
          <li
            key={note.id}
            style={{ animationDelay: `${Math.min(index, 8) * 40}ms` }}
            {...(selection ? {} : noteDragProps(note, status))}
            className="group flex min-w-0 flex-col overflow-hidden rounded-2xl border border-line bg-panel shadow-sm
              transition-[transform,box-shadow,border-color] duration-300 ease-out motion-safe:animate-fade-up
              hover:-translate-y-0.5 hover:border-red-300 hover:shadow-lg hover:shadow-red-900/5"
          >
            {selection && <div className="px-5 pt-4"><NoteCheckbox note={note} selection={selection} /></div>}
            <Link
              href={`/notes/${note.id}`}
              className="flex flex-1 flex-col gap-2 px-5 pt-5 pb-2 outline-none focus-visible:ring-2 focus-visible:ring-red-300"
            >
              <div className="flex items-start justify-between gap-2">
                <h2
                  className={`${display.className} truncate text-xl font-normal leading-snug text-ink transition-colors duration-200 group-hover:text-brand`}
                >
                  {note.title.trim() || "Untitled"}
                </h2>
                {d.pinned && <Pin size={13} className="mt-1.5 shrink-0 text-brand" aria-label="Pinned" />}
              </div>
              {note.content ? (
                <p className="line-clamp-4 break-words text-sm leading-relaxed text-gray-600">{note.content}</p>
              ) : (
                <p className="text-sm italic text-gray-400">Empty note</p>
              )}
            </Link>
            <div className="mt-auto flex items-center justify-between gap-3 px-5 pt-1 pb-4 text-[11px]">
              <span className="min-w-0 truncate text-brand">{d.collection}</span>
              <div className="flex shrink-0 items-center gap-2">
                {!selection && <NoteQuickActions note={note} status={status} />}

                {d.updated && <span className="text-gray-500">{stamp(d.updated)}</span>}
              </div>
            </div>
          </li>
        );
      })}
    </ul>
  );
}

function ListView({
  notes,
  status,
  sort,
  selection,
}: {
  notes: Note[];
  status: NoteStatus;
  sort: Sort;
  selection?: SelectionControls;
}) {
  const showCollection = notes.some((n) => details(n).collection);
  const cols = showCollection
    ? "md:grid-cols-[minmax(0,1fr)_160px_160px_auto]"
    : "md:grid-cols-[minmax(0,1fr)_160px_auto]";
  const label = "font-mono text-[9px] uppercase tracking-[0.18em] text-gray-500";

  return (
    <div className="rounded-2xl border border-line bg-panel/40">
      <div className={`hidden grid-cols-1 items-center gap-4 border-b border-line px-5 py-3 md:grid ${cols}`}>
        <span className={label}>Note</span>
        {showCollection && <span className={label}>Collection</span>}
        <span className={label}>Last updated{sort === "updated-desc" ? " ↓" : sort === "updated-asc" ? " ↑" : ""}</span>
        <span />
      </div>

      <ul>
        {notes.map((note, index) => {
          const d = details(note);
          return (
            <li
              key={note.id}
              style={{ animationDelay: `${Math.min(index, 8) * 40}ms` }}
              {...(selection ? {} : noteDragProps(note, status))}
              className={`group grid grid-cols-[minmax(0,1fr)_auto] items-center gap-x-4 gap-y-1 border-b border-line px-5 py-4 transition-colors duration-200
                last:border-b-0 hover:bg-tint/30 motion-safe:animate-fade-up ${cols}`}
            >
              <div className="flex min-w-0 items-center gap-3">
              {selection && <NoteCheckbox note={note} selection={selection} />}
              <Link
                href={`/notes/${note.id}`}
                className="min-w-0 rounded-md outline-none focus-visible:ring-2 focus-visible:ring-red-300"
              >
                <span className="flex items-center gap-2">
                  <span
                    className={`${display.className} truncate text-xl font-normal leading-snug text-ink transition-colors duration-200 group-hover:text-brand`}
                  >
                    {note.title.trim() || "Untitled"}
                  </span>
                  {d.pinned && <Pin size={13} className="shrink-0 text-brand" aria-label="Pinned" />}
                </span>
                <span className="mt-1 block truncate text-xs text-gray-600">
                  {note.content || <span className="italic text-gray-400">Empty note</span>}
                </span>
              </Link>
              </div>

              {showCollection && (
                <span className="hidden truncate text-xs text-brand md:block">{d.collection}</span>
              )}

              <span className="hidden md:block">
                {d.updated && <span className="block text-xs text-ink">{stamp(d.updated)}</span>}
                <span className="mt-0.5 block font-mono text-[10px] text-gray-500">
                  {d.words} {d.words === 1 ? "word" : "words"}
                </span>
              </span>

              {selection ? <span /> : <NoteQuickActions note={note} status={status} className="justify-self-end" revealOnHover={false} />}

              {/* Small screens: details drop under the title */}
              <span className="col-span-2 flex flex-wrap items-center gap-x-3 text-[11px] text-gray-500 md:hidden">
                {d.collection && <span className="text-brand">{d.collection}</span>}
                {d.updated && <span>{stamp(d.updated)}</span>}
                <span>
                  {d.words} {d.words === 1 ? "word" : "words"}
                </span>
              </span>
            </li>
          );
        })}
      </ul>
    </div>
  );
}

/* ---------- Page ---------- */

export function NoteList({
  status,
  folderId,
  folderName,
  folderUpdatedAt,
}: {
  status: NoteStatus;
  folderId?: string;
  folderName?: string;
  folderUpdatedAt?: string;
}) {
  const router = useRouter();
  const { getToken } = useAuth();
  const { mutate } = useSWRConfig();
  const reduce = useReducedMotion();
  const searchQuery = useSearchParams().get("q") ?? "";
  const query = folderId ? "" : searchQuery;
  const allNotes = useNotes(status, query);
  const folderNotes = useFolderNotes(folderId ?? null);
  const source = folderId
    ? folderNotes
    : { notes: allNotes.data, error: allNotes.error, isLoading: allNotes.isLoading, hasMore: false, isLoadingMore: false, loadMore: undefined };
  const { notes, error, isLoading, hasMore, isLoadingMore, loadMore } = source;

  const { createNote } = useNoteActions();

  const [creating, setCreating] = useState(false);
  const [createError, setCreateError] = useState<string | null>(null);
  const [view, setView] = useState<View>("grid");
  const [sort, setSort] = useState<Sort>("updated-desc");
  const [filter, setFilter] = useState<Filter>("all");
  const [selecting, setSelecting] = useState(false);
  const [selected, setSelected] = useState<Map<string, Note>>(new Map());
  const [selectionFolderVersion, setSelectionFolderVersion] = useState<string | null>(null);
  const [confirmRemoval, setConfirmRemoval] = useState(false);
  const [removing, setRemoving] = useState(false);
  const [removalError, setRemovalError] = useState<string | null>(null);

  function toggleSelection(note: Note) {
    setRemovalError(null);
    if (selected.has(note.id)) {
      const next = new Map(selected);
      next.delete(note.id);
      setSelected(next);
      if (next.size === 0) setSelectionFolderVersion(null);
    } else {
      if (selected.size === 0) setSelectionFolderVersion(folderUpdatedAt ?? null);
      setSelected(new Map(selected).set(note.id, note));
    }
  }

  function exitSelection() {
    setSelecting(false);
    setSelected(new Map());
    setSelectionFolderVersion(null);
    setConfirmRemoval(false);
  }

  async function handleRemove() {
    if (!folderId || !selectionFolderVersion || selected.size === 0 || removing) return;
    setRemoving(true);
    setRemovalError(null);
    try {
      await removeFolderNotes(folderId, {
        expected_folder_updated_at: selectionFolderVersion,
        notes: Array.from(selected.values(), (note) => ({
          note_id: note.id,
          expected_updated_at: note.updated_at,
          expected_status: note.archived_at ? "archived" : "active",
        })),
      }, getToken, mutate);
      exitSelection();
    } catch (cause) {
      exitSelection();
      if (cause instanceof FolderRemovalRefreshError) {
        setRemovalError(cause.message);
      } else {
        setRemovalError(`${cause instanceof Error ? cause.message : "Unable to remove notes."} Refresh the folder and select notes again before retrying.`);
        try {
          await Promise.all([
            mutate(foldersKey),
            mutate(unstable_serialize(
              () => `${foldersKey}/${folderId}/notes?limit=${folderNotesPageSize}&offset=0`,
            )),
          ]);
        } catch {
          setRemovalError("Could not refresh the folder. Reload before selecting notes again.");
        }
      }
    } finally {
      setRemoving(false);
    }
  }

  // Remember the chosen layout
  useIsoLayoutEffect(() => {
    const saved = localStorage.getItem(VIEW_KEY);
    if (saved === "grid" || saved === "list") setView(saved);
  }, []);

  function changeView(next: View) {
    setView(next);
    localStorage.setItem(VIEW_KEY, next);
  }

  const { title: metaTitle, description: metaDescription } = META[status];
  const title = folderId ? (folderName ?? "Folder") : metaTitle;
  const description = folderId ? "Notes filed in this folder." : metaDescription;
  const total = notes?.length;
  const hasPinField = !!notes?.some((n) => details(n).hasPinField);
  const pinnedCount = notes?.filter((n) => details(n).pinned).length ?? 0;

  const visible = useMemo(() => {
    if (!notes) return [];
    const base = filter === "pinned" ? notes.filter((n) => details(n).pinned) : notes;
    return sortNotes(base, sort, status === "active" && hasPinField);
  }, [notes, filter, sort, status, hasPinField]);

  const countLabel =
    total === undefined
      ? ""
      : query
        ? `${total} ${total === 1 ? "result" : "results"} for “${query}”`
        : `${total} ${total === 1 ? "note" : "notes"}`;

  async function handleInscribe() {
    if (creating) return;
    setCreating(true);
    setCreateError(null);
    try {
      const note = await createNote();
      router.push(`/notes/${note.id}`);
      // Stay in the "creating" state until navigation completes to avoid a flash
    } catch (cause) {
      setCreateError(cause instanceof Error ? cause.message : "Unable to create note");
      setCreating(false);
    }
  }

  return (
    <section className="mx-auto w-full max-w-6xl">
      <header className="mb-8 flex flex-col gap-3 motion-safe:animate-fade-up">
        <p className="font-mono text-[10px] uppercase tracking-[0.2em] text-brand">
          Carta{countLabel && <span className="tabular-nums"> / {countLabel}</span>}
        </p>
        <h1 className={`${display.className} text-4xl font-light tracking-tight text-ink sm:text-5xl`}>{title}</h1>
        <p className="max-w-xl text-sm leading-relaxed text-gray-600 sm:text-base">{description}</p>
        {folderId && (
          <Link href={`/ask?folder=${encodeURIComponent(folderId)}`} className="inline-flex w-fit items-center gap-2 rounded-full bg-tint px-4 py-2 text-sm font-medium text-brand hover:bg-chrome focus-visible:outline-2 focus-visible:outline-brand">
            <Sparkles size={16} /> Ask AI about this folder
          </Link>
        )}
      </header>

      {notes && (
        <div className="mb-6 flex flex-wrap items-center justify-between gap-x-4 gap-y-3">
          <div className="flex flex-wrap items-center gap-x-5 gap-y-2 text-xs">
            <FilterTab active={filter === "all"} onClick={() => setFilter("all")}>
              All {status === "active" ? "notes" : title.toLowerCase()} · {total}
            </FilterTab>
            {hasPinField && (
              <FilterTab active={filter === "pinned"} onClick={() => setFilter("pinned")}>
                Pinned · {pinnedCount}
              </FilterTab>
            )}
            <SortMenu sort={sort} onChange={setSort} />
          </div>

          <div className="flex flex-wrap items-center gap-3">
            <ViewToggle view={view} onChange={changeView} />
            {folderId && (
              <>
                <Button type="button" variant="outline" className="rounded-full border-line-strong bg-panel text-ink hover:bg-tint" onClick={() => {
                  setRemovalError(null);
                  if (selecting) exitSelection();
                  else setSelecting(true);
                }}>
                  {selecting ? "Cancel selection" : "Select notes"}
                </Button>
                {selecting && (
                  <Button type="button" className="rounded-full bg-button text-white hover:bg-button-hover" disabled={selected.size === 0 || !selectionFolderVersion} onClick={() => setConfirmRemoval(true)}>
                    <FolderMinus size={16} /> Remove from folder ({selected.size})
                  </Button>
                )}
              </>
            )}
            {status === "active" && !folderId && (
              <Button
                type="button"
                onClick={handleInscribe}
                disabled={creating}
                className="h-11 gap-2 rounded-full bg-button px-6 text-white shadow-sm
                  transition-[transform,box-shadow,background-color] duration-200 ease-out
                  hover:-translate-y-0.5 hover:bg-button-hover hover:shadow-lg hover:shadow-red-900/25
                  active:translate-y-0 active:scale-[0.98] disabled:opacity-80"
              >
                {creating ? <Loader2 size={16} className="animate-spin" /> : <PenLine size={16} />}
                {creating ? "Inscribing..." : "Inscribe Note"}
              </Button>
            )}
          </div>
        </div>
      )}

      {createError && (
        <p role="alert" className="-mt-3 mb-5 text-xs text-red-600 sm:text-right dark:text-brand">
          {createError}
        </p>
      )}
      {removalError && <p role="alert" className="mb-5 text-sm text-red-600 dark:text-brand">{removalError}</p>}

      {isLoading && <SkeletonGrid />}

      {error && (
        <p
          role="alert"
          className="rounded-xl border border-line-strong bg-red-50 p-4 text-sm text-red-700 dark:text-brand"
        >
          {error.message}
        </p>
      )}

      {!isLoading && !error && notes && visible.length === 0 && (
        <div className="flex flex-col items-center gap-3 rounded-2xl border border-dashed border-line-strong py-16 text-center motion-safe:animate-fade-up">
          <FileText className="text-brand/60" size={32} />
          <p className="text-sm text-gray-500">
            {query
              ? "No notes match your search."
              : filter === "pinned"
                ? "No pinned notes yet."
                : "No notes here yet."}
          </p>
        </div>
      )}

      {visible.length > 0 && (
        <AnimatePresence mode="wait" initial={false}>
          <motion.div
            key={view}
            initial={reduce ? false : { opacity: 0, y: 8 }}
            animate={{ opacity: 1, y: 0 }}
            exit={reduce ? undefined : { opacity: 0, y: -6 }}
            transition={{ duration: 0.22, ease }}
          >
            {view === "grid" ? (
              <GridView notes={visible} status={status} selection={selecting ? { selected: new Set(selected.keys()), toggle: toggleSelection } : undefined} />
            ) : (
              <ListView notes={visible} status={status} sort={sort} selection={selecting ? { selected: new Set(selected.keys()), toggle: toggleSelection } : undefined} />
            )}
          </motion.div>
        </AnimatePresence>
      )}

      {hasMore && loadMore && (
        <div className="mt-8 flex justify-center">
          <Button type="button" variant="outline" onClick={loadMore} disabled={isLoadingMore} className="rounded-full">
              {isLoadingMore && <Loader2 size={16} className="animate-spin" />}
              {isLoadingMore ? "Loading..." : "Load more"}
          </Button>
        </div>
      )}
      <Dialog open={confirmRemoval} onOpenChange={(open) => {
        if (!open && !removing) setConfirmRemoval(false);
      }}>
        <DialogContent showCloseButton={!removing} className="max-h-[calc(100dvh-2rem)] overflow-y-auto border border-line bg-panel p-6 text-ink sm:max-w-md">
          <DialogHeader className="pr-8">
            <DialogTitle className="text-xl">Remove from folder?</DialogTitle>
            <DialogDescription className="text-gray-600">
              The selected {selected.size === 1 ? "note remains" : "notes remain"} intact and {selected.size === 1 ? "becomes" : "become"} unfiled. No notes will be deleted.
            </DialogDescription>
          </DialogHeader>
          <ul className="max-h-48 overflow-y-auto rounded-xl border border-line bg-surface p-3 text-sm text-ink">
            {Array.from(selected.values(), (note) => <li key={note.id} className="break-words py-1">{note.title.trim() || "Untitled"} {note.archived_at && <span className="text-gray-500">(archived)</span>}</li>)}
          </ul>
          <DialogFooter className="-mx-6 -mb-6 border-line bg-chrome/50 p-6">
            <Button type="button" variant="outline" className="border-line-strong bg-surface text-ink hover:bg-chrome" disabled={removing} onClick={() => setConfirmRemoval(false)}>Cancel</Button>
            <Button type="button" className="bg-button text-white hover:bg-button-hover" disabled={removing} onClick={() => void handleRemove()}>
              {removing && <Loader2 size={16} className="animate-spin" />} Remove from folder
            </Button>
          </DialogFooter>
        </DialogContent>
      </Dialog>
    </section>
  );
}
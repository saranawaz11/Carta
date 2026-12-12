"use client";

import { useState, type FormEvent } from "react";
import { FolderPlus, Loader2 } from "lucide-react";

import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from "@/components/ui/dialog";
import { Button } from "@/components/ui/button";

export const FOLDER_NAME_MAX = 60;

interface FolderDialogProps {
  open: boolean;
  onOpenChange: (open: boolean) => void;
  title: string;
  submitLabel: string;
  initialName?: string;
  onSubmit: (name: string) => Promise<void>;
}

export function FolderDialog({
  open,
  onOpenChange,
  title,
  submitLabel,
  initialName = "",
  onSubmit,
}: FolderDialogProps) {
  const [name, setName] = useState(initialName);
  const [error, setError] = useState<string | null>(null);
  const [saving, setSaving] = useState(false);

  async function handleSubmit(e: FormEvent) {
    e.preventDefault();
    const trimmed = name.trim();
    if (!trimmed) {
      setError("Folder name is required.");
      return;
    }
    if (trimmed.length > FOLDER_NAME_MAX) {
      setError(`Folder name must be ${FOLDER_NAME_MAX} characters or fewer.`);
      return;
    }
    setSaving(true);
    setError(null);
    try {
      await onSubmit(trimmed);
      onOpenChange(false);
    } catch (err) {
      setError(err instanceof Error ? err.message : "Something went wrong. Please try again.");
    } finally {
      setSaving(false);
    }
  }

  return (
    <Dialog open={open} onOpenChange={(next) => !saving && onOpenChange(next)}>
      <DialogContent showCloseButton={!saving} className="max-h-[calc(100dvh-2rem)] overflow-y-auto border border-line bg-panel p-6 text-ink sm:max-w-md">
        <form onSubmit={handleSubmit} className="flex flex-col gap-6">
          <DialogHeader className="pr-8">
            <span className="mb-1 flex size-11 items-center justify-center rounded-xl bg-tint text-brand">
              <FolderPlus size={21} />
            </span>
            <DialogTitle className="text-xl">{title}</DialogTitle>
            <DialogDescription className="text-gray-600">
              Give your folder a name to keep your notes organized.
            </DialogDescription>
          </DialogHeader>

          <div className="flex flex-col gap-2">
            <label htmlFor="folder-name" className="text-sm font-medium text-ink">Folder name</label>
            <input
              id="folder-name"
              autoFocus
              value={name}
              onChange={(e) => setName(e.target.value)}
              maxLength={FOLDER_NAME_MAX + 20}
              placeholder="Folder name"
              aria-label="Folder name"
              aria-invalid={error ? true : undefined}
              aria-describedby={error ? "folder-dialog-error" : undefined}
              className="w-full rounded-xl border border-line-strong bg-surface px-4 py-3 text-sm text-ink outline-none placeholder:text-gray-500 focus:ring-2 focus:ring-brand/50"
            />
            {error && (
              <p id="folder-dialog-error" role="alert" className="text-xs text-red-600 dark:text-brand">
                {error}
              </p>
            )}
          </div>

          <DialogFooter className="-mx-6 -mb-6 border-line bg-chrome/50 p-6">
            <Button type="button" variant="outline" className="border-line-strong bg-surface text-ink hover:bg-chrome" onClick={() => onOpenChange(false)} disabled={saving}>
              Cancel
            </Button>
            <Button type="submit" className="bg-button text-white hover:bg-button-hover" disabled={saving}>
              {saving && <Loader2 size={16} className="animate-spin" />}
              {submitLabel}
            </Button>
          </DialogFooter>
        </form>
      </DialogContent>
    </Dialog>
  );
}

defmodule Ebox.Web.Style do
  @moduledoc """
  The look of Ebox's fragments in a host (protocol `styled`, the class
  message `:style`): a letter as on Ebox's own letter page, with the
  subject set like a letter, the deadline as a stamp, the facts as a list
  and Claude's reading as a note.

  The host scopes the rules to Ebox's own fragments. Everything Ebox names
  begins with `ebox-`; colours come from the host's tokens (`--mu-…`), so
  the light and dark themes follow the host. No `url()`, `@import` or
  fixed positions (`ARCHITECTURE.md`, "Systemets eget stylesheet").
  """

  @css """
  .ebox-letter{
    --ebox-ui:"Avenir Next","Avenir",-apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif;
    --ebox-serif:"Charter","Iowan Old Style",Georgia,serif;
    --ebox-note:color-mix(in srgb,var(--mu-accent) 9%,var(--mu-surface));
    --ebox-field:color-mix(in srgb,var(--mu-bg) 70%,var(--mu-surface));
    font:15px/1.5 var(--ebox-ui);color:var(--mu-ink);-webkit-font-smoothing:antialiased}
  .ebox-letter p{margin:0}

  .ebox-subject{font:600 23px/1.25 var(--ebox-serif);margin:0 0 14px;text-wrap:balance;overflow-wrap:anywhere}

  .ebox-deadline{display:flex;flex-wrap:wrap;gap:4px 10px;align-items:baseline;font-size:15px}
  .ebox-deadline span{font-size:13px;font-weight:600;color:var(--mu-muted)}
  .ebox-late span,.ebox-soon span{color:var(--mu-bad)}
  .ebox-late strong{color:var(--mu-bad)}
  .ebox-expired strong{text-decoration:line-through;color:var(--mu-muted)}
  .ebox-basis{margin-top:2px;font-size:13px;color:var(--mu-muted)}

  .ebox-facts{display:grid;grid-template-columns:auto 1fr;gap:3px 14px;margin:16px 0;font-size:14px}
  .ebox-facts dt{color:var(--mu-muted)}
  .ebox-facts dd{margin:0;min-width:0;overflow-wrap:anywhere}
  .ebox-stamps{display:flex;flex-wrap:wrap;gap:6px}
  .ebox-stamp{font-size:12px;font-weight:600;padding:1px 8px;border-radius:999px;white-space:nowrap;color:var(--mu-muted);box-shadow:inset 0 0 0 1px var(--mu-line)}
  .ebox-stamp-bad{background:var(--mu-bad);color:var(--mu-surface);box-shadow:none}
  .ebox-stamp-warn{color:var(--mu-warn);box-shadow:inset 0 0 0 1px var(--mu-warn)}
  .ebox-stamp-ok{color:var(--mu-ok);box-shadow:inset 0 0 0 1px var(--mu-ok)}

  .ebox-note{background:var(--ebox-note);border-radius:10px;padding:14px 16px;margin:18px 0;font-size:14px}
  .ebox-note h3{margin:0 0 6px;font-size:13px;font-weight:600;color:var(--mu-muted)}
  .ebox-note p + p{margin-top:8px}
  .ebox-imp strong{color:var(--mu-bad)}
  .ebox-notimp strong{color:var(--mu-muted)}
  .ebox-todo{font-weight:600}
  .ebox-quiet{color:var(--mu-muted)}

  .ebox-file{display:grid;gap:8px;margin:0;padding:0;border:0;background:none}
  .ebox-file label{display:grid;gap:4px;font-size:13px;font-weight:600;color:var(--mu-ink)}
  .ebox-file select,.ebox-file input{box-sizing:border-box;font:inherit;font-size:14px;font-weight:400;width:100%;padding:6px 8px;border-radius:7px;border:1px solid var(--mu-line);background:var(--ebox-field);color:var(--mu-ink)}
  .ebox-file .ebox-newfolder{display:none}
  .ebox-file:has(option[value="__new__"]:checked) .ebox-newfolder{display:grid}
  .ebox-error{color:var(--mu-bad);font-size:14px;font-weight:600;margin-bottom:8px}
  .ebox-hint{margin-top:8px;font-size:13px;color:var(--mu-muted)}

  .ebox-button{display:inline-block;font:inherit;font-size:14px;font-weight:500;padding:7px 14px;border-radius:7px;border:1px solid var(--mu-line);background:var(--ebox-field);color:var(--mu-ink);cursor:pointer}
  .ebox-button:hover{border-color:var(--mu-muted)}
  .ebox-primary{justify-self:start;background:var(--mu-ink);border-color:var(--mu-ink);color:var(--mu-surface)}
  .ebox-primary:hover{opacity:.9;border-color:var(--mu-ink)}
  .ebox-quietbutton{background:transparent;border-color:transparent;color:var(--mu-muted)}
  .ebox-quietbutton:hover{color:var(--mu-ink);border-color:transparent}
  .ebox-minor{display:flex;flex-wrap:wrap;gap:8px;align-items:center;margin-top:12px}
  .ebox-done{color:var(--mu-ok);font-size:13px}

  .ebox-tabs{display:flex;flex-wrap:wrap;gap:6px;margin:20px 0 10px;border:0}
  .ebox-tab{font-size:13px;padding:4px 10px;border-radius:7px;border:0;color:var(--mu-muted);cursor:pointer;max-width:320px;overflow:hidden;white-space:nowrap;text-overflow:ellipsis}
  .ebox-tab:hover{color:var(--mu-ink);background:var(--ebox-field)}
  .ebox-tab-on{color:var(--mu-ink);background:var(--ebox-field);box-shadow:inset 0 0 0 1px var(--mu-line);font-weight:600}
  .ebox-n{margin-left:6px;opacity:.75;font-weight:400}
  .ebox-nofiles{margin-top:20px;color:var(--mu-muted);font-size:14px}
  """

  @doc "The stylesheet."
  def css, do: @css
end

---
name: printing
description: Print files on the home Canon TS3400 via CUPS (lp). Use when asked to print a document, PDF or image, check the printer, or clear a stuck print job.
---

# Printing

Default printer: the home Canon TS3400 (queue `Canon_TS3400`, `dnssd://`, no fixed IP), set up on every Linux host. Only reachable when the host is on the home LAN. Only print what the user asked for. Output is colour A4 by default. Always pass `-o print-scaling=fit` so the page scales into the printable area (this Canon clips ~3–5 mm at the edges otherwise).

## Print

```bash
lp -o print-scaling=fit file.pdf                                   # PDF, text, images
lp -n 2 -o print-scaling=fit -o sides=one-sided file.pdf           # copies
lp -o print-scaling=fit -o print-color-mode=monochrome -o print-quality=3 file.pdf   # cheap: black, draft
lp -o print-scaling=fit -o page-ranges=1-2 file.pdf
```

Printing is not undoable: for a test, use `echo "Test OK" | lp -o print-scaling=fit -o print-color-mode=monochrome -o print-quality=3`.

## Check

```bash
lpstat -p -o                         # printer state and queued jobs
ipptool -tv ipp://localhost/printers/Canon_TS3400 get-printer-attributes.test | grep -E "printer-state |state-reasons"
```

`media-empty-error`, `media-needed-error` or `spool-area-full-report` in `printer-state-reasons` means out of paper: tell the user to load paper; the queued job then prints. Do not resend.

## Fix

- Stuck job: `cancel <job-id>` (or `cancel -a Canon_TS3400` only if the user agrees).
- Printer not found: `avahi-browse -rt _ipp._tcp` should list `Canon TS3400 series`. If not, the printer is off or on another network.
- Setup lives in dotfiles `modules/programs/home-printing.linux.nix`.

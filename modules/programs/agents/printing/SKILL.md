---
name: printing
description: Print files on the home Canon TS3400 from Mara via CUPS (lp). Use when asked to print a document, PDF or image, check the printer, or clear a stuck print job.
---

# Printing

Default printer: `Canon_TS3400` (home Canon TS3400, `dnssd://` queue, no fixed IP). Only print what the user asked for. Output is colour A4 by default.

## Print

```bash
lp -d Canon_TS3400 file.pdf                                   # PDF, text, images
lp -d Canon_TS3400 -n 2 -o sides=one-sided file.pdf           # copies
lp -d Canon_TS3400 -o print-color-mode=monochrome -o print-quality=3 file.pdf   # cheap: black, draft
lp -d Canon_TS3400 -o page-ranges=1-2 file.pdf
```

Printing is not undoable: for a test, use `echo "Test OK" | lp -d Canon_TS3400 -o print-color-mode=monochrome -o print-quality=3`.

## Check

```bash
lpstat -p -o                         # printer state and queued jobs
ipptool -tv ipp://<ip>/ipp/print get-printer-attributes.test | grep -E "printer-state |state-reasons"
```

`media-empty-error`, `media-needed-error` or `spool-area-full-report` in `printer-state-reasons` means out of paper: tell the user to load paper; the queued job then prints. Do not resend.

## Fix

- Stuck job: `cancel <job-id>` (or `cancel -a Canon_TS3400` only if the user agrees).
- Printer not found: `avahi-browse -rt _ipp._tcp` should list `Canon TS3400 series`. If not, the printer is off or on another network.
- Setup lives in dotfiles `modules/programs/home-printing.linux.nix`.

# OpenOS / OpenComputers / GTNH project notes

This file records runtime-specific behavior and verified API contracts for this project.
Target environment: GTNH 1.7.10, OpenComputers, OpenOS 1.8.9, Lua 5.3, 4 MB computer.

## OpenComputers Lua runtime

- Do not assume the full standard Lua global environment is available. In this GTNH/OpenComputers runtime, `collectgarbage` is absent; do not call it as a memory-management strategy.
- Garbage collection is managed by the VM. Yield during long work using `event.pull(timeout)` or `os.sleep(0)` where appropriate. Avoid retaining large temporary tables and release references when finished.
- For memory telemetry use `computer.freeMemory()` and `computer.totalMemory()` (bytes). Check that long-running loops yield; do not try to force a collection.
- OpenOS file `handle:close()` can return `nil` on success. Do not treat nil alone as failure. Use protected invocation and treat thrown errors, explicit false, or nil accompanied by an error as failure.
- Writes are buffered. Check `write()`, then `flush()`, then close. Apply the same OpenOS nil-success handling to close.
- Component proxy methods may be callable userdata/tables, not only Lua functions. Do not rely on `type(method) == "function"`; use a callable check or safely invoke the method.
- Do not add a shebang to Lua launchers in this project unless explicitly requested. In particular, avoid `#!/usr/bin/env lua` on OpenOS launchers.

## Inventory and transfer rules

- OpenComputers inventory stack descriptors expose the physical count in `size` and maximum stack size in `maxSize`. Re-read source and destination slot contents after every transfer; do not assume the requested count moved.
- Transposer `transferItem(sourceSide, sinkSide, count, sourceSlot, sinkSlot)` returns the number of items actually moved. The count is a maximum/request, not proof of movement.
- Inventory Controller `suckFromSlot(side, slot, count)` and `dropIntoSlot(side, slot, count)` move up to the requested count. Check physical stack counts before and after.
- A stack of genetically identical bees is still multiple physical bees. Scan and recovery code must preserve the full count, not silently process/return only one.
- `bee_storage.reserved_slot` is the final physical slot and contains the template drone stack. Generic inventory selection, sorting, scanning, recovery, and output routing must never use it as an ordinary source or destination.
- The imprint workflow has one narrow exception: it may consume exactly one drone from the reserved template stack into the breeder's configured drone input slot. This must be a dedicated, verified path; no other operation may transfer from or into the reserved slot. The remaining template stack must be verified after the transfer.

## Project machine topology

- Alveary/breeder: princess input slot 1, drone input slot 2, output slots 3..9.
- Advanced Scanner II is accessed as a GregTech `gt.blockmachine` component. Configured scanner input slot is 6 and output slot is 7.
- bee_storage ordinary slots hold bees/archive/hybrids; the final slot is reserved for the template drone stack.
- recovery and overflow storage are separate compressed chests. Never use the reserved template slot as a fallback destination.

## Scanner invariants

- Before a scan, observe the exact source slot and its physical stack count.
- Transfer the full observed bee stack to the scanner input; do not hard-code a count of one.
- The EnderIO Item Conduit extracts only from the scanner output and pushes results into ordinary bee_storage. The driver waits for the scanner to be explicitly inactive and both input/output slots to be empty before submitting the next bee.
- The conduit may remove the output between Lua polls, so the driver does not race it to read the output slot. Instead, it verifies the complete batch with one bee_storage snapshot after all offspring have passed through the scanner.
- Storage preparation records unscanned source slots once, scans the pending bees sequentially, then takes one final snapshot. It must not rescan all 243 storage slots after every bee.
- Breeder outputs that are not configured bee items are routed to overflow_storage.
- The reserved template slot is checked after the batch. Any conduit output merged into that slot is separated back into ordinary storage; the original template count and identity are preserved.
- On timeout or error, leave the item in its observed machine/storage location and report the incomplete batch. A successful transfer callback alone is not proof of a complete scan.

## Research / source references

These are upstream OpenComputers API references, not guarantees about every GTNH fork or addon implementation. Re-check the installed GTNH/OC build when behavior differs.

- Inventory Controller API: https://ocdoc.cil.li/component:inventory_controller
  - Documents stack descriptor `size`, `dropIntoSlot`/`suckFromSlot` optional counts, and `getSlotStackSize`.
- Transposer API: https://ocdoc.cil.li/component:transposer
  - Documents `transferItem(sourceSide, sinkSide, count, sourceSlot, sinkSlot)` and `getSlotStackSize`.
- OpenComputers 1.7.10 OpenOS install script: https://github.com/MightyPirates/OpenComputers/blob/master-MC1.7.10/src/main/resources/assets/opencomputers/loot/openos/bin/install.lua
  - Uses `computer.freeMemory()` and yields with `os.sleep(0)` when memory is low, rather than calling `collectgarbage()`.
- Computer API: https://ocdoc.cil.li/api:computer
  - Documents both `computer.freeMemory()` and `computer.totalMemory()` in bytes.
- OpenComputers runtime overview: https://ocdoc.cil.li/start
  - Documents the VM's forced yielding / regular yield behavior and pause/resume model.

## Maintenance policy

- Prefer upstream OpenComputers documentation and source for generic APIs; prefer the exact GTNH 1.7.10 mod source/config for GregTech scanner behavior.
- Treat addon-specific behavior (notably GT blockmachine scanner callbacks and bee stack processing) as unverified until tested in the user's installed pack.
- Do not claim in-game validation unless the user has tested the change in the actual world.
- Keep changes incremental and preserve local `/etc/gtnh-bees.cfg`.







local FurnitureProfileDiagnostics = {}

function FurnitureProfileDiagnostics.new()
    return {
        files = {},
        duplicateRowsDetected = 0,
        malformedRows = {},
        rejectedRows = {},
        missingFiles = {},
        tableObjectsLoaded = 0,
        chairProfilesLoaded = 0,
        bedProfilesLoaded = 0,
        chairVariantsLoaded = 0,
        bedVariantsLoaded = 0,
        animationOffsetsLoaded = 0,
        legacyRowsLoaded = 0,
    }
end

function FurnitureProfileDiagnostics.addFile(diag, fileDiag)
    if not fileDiag then return end
    table.insert(diag.files, fileDiag)
    if fileDiag.missing then
        table.insert(diag.missingFiles, fileDiag.path or "unknown")
    end
    if fileDiag.rejectedRows then
        for _, r in ipairs(fileDiag.rejectedRows) do
            table.insert(diag.rejectedRows, { path = fileDiag.path or "unknown", row = r })
        end
    end
end

function FurnitureProfileDiagnostics.formatForLog(diag)
    if not diag then return "[FurnitureProfileDiagnostics] no diagnostics" end
    local lines = {}
    table.insert(lines, "[FurnitureProfileDiagnostics]")
    table.insert(lines, string.format("  chairProfilesLoaded=%d bedProfilesLoaded=%d",
        diag.chairProfilesLoaded or 0, diag.bedProfilesLoaded or 0))
    table.insert(lines, string.format("  chairVariantsLoaded=%d bedVariantsLoaded=%d",
        diag.chairVariantsLoaded or 0, diag.bedVariantsLoaded or 0))
    table.insert(lines, string.format("  animationOffsetsLoaded=%d tableObjectsLoaded=%d legacyRowsLoaded=%d",
        diag.animationOffsetsLoaded or 0, diag.tableObjectsLoaded or 0, diag.legacyRowsLoaded or 0))
    table.insert(lines, string.format("  duplicateRowsDetected=%d rejectedRows=%d missingFiles=%d",
        diag.duplicateRowsDetected or 0, #diag.rejectedRows, #diag.missingFiles))
    if #diag.missingFiles > 0 then
        table.insert(lines, "  Missing files:")
        for _, p in ipairs(diag.missingFiles) do
            table.insert(lines, "    " .. tostring(p))
        end
    end
    if #diag.rejectedRows > 0 then
        table.insert(lines, "  Rejected rows:")
        for _, e in ipairs(diag.rejectedRows) do
            local rid = e.row and e.row.recordId or "?"
            local reason = e.row and e.row.reason or "?"
            table.insert(lines,
                string.format("    %s record=%s reason=%s", tostring(e.path), tostring(rid), tostring(reason)))
        end
    end
    return table.concat(lines, "\n")
end

return FurnitureProfileDiagnostics

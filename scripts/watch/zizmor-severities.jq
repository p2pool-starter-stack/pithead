{fingerprint: $fp, findings: [.[] | {severity: (.determinations.severity // "Unknown")}]}

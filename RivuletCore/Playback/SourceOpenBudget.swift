// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import AetherEngine

// File playback's open budget (#941): 30s for the first byte lets a spun-down drive wake in
// one leg; worst case 55s stays under tvOS's 60s startup deadline, so failures fall back to HLS.
enum SourceOpenBudget {
    static let policy = SourceOpenPolicy(firstByteTimeout: 30, sizeProbeTimeout: 25)
}
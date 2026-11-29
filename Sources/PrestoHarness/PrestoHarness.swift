//
//  PrestoHarness.swift
//  PrestoHarness
//
//  Run with: droppykit run
//

import DroppyKit
import DroppyKitHarness
import Presto

@main
struct PrestoHarness: DropletHarnessApp {
    static func makeDroplet() -> any Droplet { PrestoDroplet() }
}

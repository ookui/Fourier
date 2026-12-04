import Foundation
import Testing

@testable import FourierEngine

struct WindIPCTests {
  private func withWorker(_ run: (WindProcessChannel) throws -> Void) throws {
    let fm = FileManager.default
    let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: folder) }
    let file = folder.appendingPathComponent("fixture")
    let script = #"""
      #!/usr/bin/perl
      use JSON::PP;
      $|=1;
      exit 2 unless $ARGV[0] eq '--wind-worker';
      while (<STDIN>) {
        my $row = decode_json($_);
        my $token = $row->{token};
        my $op = $row->{op};
        if ($op eq 'die') { exit 17; }
        if ($op eq 'hang') { sleep 30; }
        print "debug from vendor SDK\n";
        print "FOURIER_REPLY={broken}\n";
        print "FOURIER_REPLY=", encode_json({token=>$token+1,data=>{pid=>-1}}), "\n";
        print "FOURIER_RE";
        select(undef,undef,undef,0.006);
        print "PLY=", encode_json({token=>$token,data=>{pid=>$$,op=>$op}}), "\n";
        if ($op eq 'last') { exit 0; }
      }
      """#
    try script.write(to: file, atomically: false, encoding: .utf8)
    try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
    let channel = WindProcessChannel(executable: file)
    defer { channel.close() }
    try run(channel)
  }

  @Test func reusesWorkerAndIgnoresForeignReplies() throws {
    try withWorker { channel in
      let a = try channel.call("first", [:], until: .now() + 3)
      let b = try channel.call("last", [:], until: .now() + 3)
      #expect(a["op"] as? String == "first")
      #expect(b["op"] as? String == "last")
      #expect(a["pid"] as? Int == b["pid"] as? Int)
    }
  }

  @Test func restartsAfterCrashTimeoutAndReset() throws {
    try withWorker { channel in
      let original = try channel.call("hello", [:], until: .now() + 3)
      #expect(throws: EngineFailure.self) { try channel.call("die", [:], until: .now() + 3) }
      #expect(throws: EngineFailure.self) { try channel.call("hang", [:], until: .now() + 0.2) }
      let next = try channel.call("hello", [:], until: .now() + 3)
      #expect(next["pid"] as? Int != original["pid"] as? Int)
      channel.reset()
      let reset = try channel.call("again", [:], until: .now() + 3)
      #expect(reset["op"] as? String == "again")
      #expect(reset["pid"] as? Int != next["pid"] as? Int)
    }
  }

  @Test func closesDuringBlockedVendorCall() throws {
    try withWorker { channel in
      _ = try channel.call("hello", [:], until: .now() + 3)
      let finished = DispatchSemaphore(value: 0)
      DispatchQueue.global().async {
        defer { finished.signal() }
        #expect(throws: EngineFailure.self) { try channel.call("hang", [:], until: .now() + 20) }
      }
      Thread.sleep(forTimeInterval: 0.05)
      channel.close()
      #expect(finished.wait(timeout: .now() + 1) == .success)
      #expect(!channel.isRunning)
      #expect(throws: EngineFailure.self) { try channel.call("again", [:], until: .now() + 1) }
    }
  }
}

import Testing
@testable import Qiqiao

@Test func digitConsensusPreservesLayoutAndRequiresAgreement() {
  let original = "编号 1098\n价 88.99，单号 0098"
  let sample = "1008 89 99 0098"
  #expect(ImageReading.reconcileDigits(original, sample, sample) == "编号 1008\n价 88.99，单号 0098")
  #expect(ImageReading.reconcileDigits(original, sample, original) == original)
  for ambiguous in ["1008 0098", "1008 8899 0098", "1008 88 99 098", "1111 88 99 0098"] {
    #expect(ImageReading.reconcileDigits(original, ambiguous, ambiguous) == original)
  }
}

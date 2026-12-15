defmodule Dragonex.ProtocolFeedbackR10Test do
  @moduledoc """
  r10 top-10 #8: a closure rejected for carrying other tools names what did
  not run, and a turn that exhausted tool retries is not reported as a
  provider error.
  """

  use ExUnit.Case, async: true

  alias Dragonex.Narration.Contract
  alias Dragonex.ProviderFailure

  test "the mixed-completion feedback names the dropped tools" do
    text = Contract.feedback({:mixed_completion, ["record_npc_statement", "establish_fact"]})
    assert text =~ "record_npc_statement, establish_fact"
    assert text =~ "No fueron rechazadas"

    assert Contract.feedback({:mixed_completion, []}) == Contract.feedback(:mixed_completion)
  end

  test "exhausted retries are their own category" do
    assert %{category: :retries_exhausted, reason: reason} =
             ProviderFailure.describe({:tool_retries_exhausted, "establish_fact", :boom}, "t1")

    assert reason =~ "establish_fact"

    assert %{category: :retries_exhausted} =
             ProviderFailure.describe({:output_retries_exhausted, :x}, "t1")

    assert %{category: :provider_error} = ProviderFailure.describe(:something_else, "t1")
  end
end

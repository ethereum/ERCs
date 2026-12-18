require 'fileutils'
require 'minitest/autorun'
require 'open3'
require 'tmpdir'
require 'yaml'

class AutoReviewWorkflowsTest < Minitest::Test
  def setup
    @directory = Dir.mktmpdir('auto-review-test-')
    @output = File.join(@directory, 'output')
    @artifact = File.join(@directory, 'pr-number.txt')
    @trigger_steps = workflow('auto-review-trigger.yml').fetch('jobs').fetch('trigger').fetch('steps')
    @review_steps = workflow('auto-review-bot.yml').fetch('jobs').fetch('auto-review-bot').fetch('steps')
  end

  def teardown
    FileUtils.remove_entry(@directory)
  end

  def test_unrelated_comment_marker_emits_skip_output
    _, status = run_step(@trigger_steps, 'Mark Unrelated Comment')
    assert status.success?
    assert_equal "skip\n", File.read(@artifact)

    output, status = save_pr_number
    assert status.success?
    assert_equal "skip=true\n", output
  end

  def test_comment_retrigger_step_preserves_pr_number
    _, status = run_step(@trigger_steps, 'Write PR Number - Comment Retrigger', 'PR_NUMBER' => '2319')
    assert status.success?

    output, status = save_pr_number
    assert status.success?
    assert_equal "pr=2319\n", output
  end

  def test_invalid_pr_numbers_fail
    ['', '0', '-1', '123bad', "123\nskip=true", "skip\n123", "\nskip", ' 123 ', 'skip '].each do |value|
      File.write(@artifact, value)
      output, status = save_pr_number
      refute status.success?, "expected #{value.inspect} to fail"
      assert_empty output
    end
  end

  def test_missing_artifact_fails
    output, status = save_pr_number
    refute status.success?
    assert_empty output
  end

  private

  def workflow(name)
    YAML.safe_load_file(File.expand_path("../workflows/#{name}", __dir__))
  end

  def run_step(steps, name, env = {})
    step = steps.find { |item| item['name'] == name }
    raise "Missing workflow step: #{name}" unless step

    stdout, stderr, status = Open3.capture3(
      { 'GITHUB_OUTPUT' => @output }.merge(env),
      'bash', '--noprofile', '--norc', '-e', '-o', 'pipefail', '-c', step.fetch('run'),
      chdir: @directory
    )
    [stdout + stderr, status]
  end

  def save_pr_number
    File.write(@output, '')
    _, status = run_step(@review_steps, 'Save PR Number')
    [File.read(@output), status]
  end
end

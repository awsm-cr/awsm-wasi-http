require "./spec_helper"

# Compiles and runs the Crystal snippets of README.md, as a reader would.
private def run_snippets(directory : String) : Array({String, String})
  root = File.expand_path("..", __DIR__)
  path = {File.join(root, "lib"), File.join(root, "src"), ENV["CRYSTAL_PATH"]? || `crystal env CRYSTAL_PATH`.strip}.join(':')
  File.read(File.join(root, "README.md")).scan(/^```crystal\n(.*?)^```/m).map_with_index do |snippet, index|
    source = File.join(directory, "#{File.basename(directory)}-#{index}.cr")
    File.write(source, snippet[1])
    output, error = IO::Memory.new, IO::Memory.new
    status = Process.run("crystal", ["run", "--no-color", source], chdir: directory, env: {"CRYSTAL_PATH" => path}, output: output, error: error)
    {output.to_s, status.success? ? "" : error.to_s}
  end
end

describe "README.md" do
  it "contains only snippets that work" do
    directory = File.tempname("awsm-readme")
    Dir.mkdir_p(directory)
    begin
      run_snippets(directory).should eq [{"200\nYou asked for /status\nRequestDenied\n", ""}]
    ensure
      FileUtils.rm_rf(directory)
    end
  end
end

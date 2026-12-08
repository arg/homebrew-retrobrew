class OpensearchAT350 < Formula
  desc "OpenSearch with the mapper-murmur3 and k-NN (Faiss) plugins"
  homepage "https://github.com/opensearch-project/OpenSearch"
  url "https://github.com/opensearch-project/OpenSearch/archive/refs/tags/3.5.0.tar.gz"
  sha256 "b57b3bf4945d6759f31fbc76042c8ffdb5159bd12caf7738865f1b08d93f55c6"
  license "Apache-2.0"

  depends_on "cmake" => :build
  depends_on "gcc" => :build
  depends_on "libomp"
  depends_on :macos
  depends_on "openjdk@25"

  conflicts_with "opensearch", because: "both install the same binaries and share config and data paths"

  resource "knn-plugin" do
    url "https://search.maven.org/remotecontent?filepath=org/opensearch/plugin/opensearch-knn/3.5.0.0/opensearch-knn-3.5.0.0.zip"
    sha256 "99fdf3ac9ef95974e276298b83a58532bf21ba13bd5fd96a4b59465b7e613309"
  end

  resource "knn-source" do
    url "https://github.com/opensearch-project/k-NN/archive/refs/tags/3.5.0.0.tar.gz"
    sha256 "32701efe9a4e215ce6ddde38d8c3c17a08b1c4ed7d553864e1109885e199aad5"
  end

  resource "faiss" do
    url "https://github.com/facebookresearch/faiss/archive/5616caad4cea4e8326cdef90aa177bd618af8531.tar.gz"
    version "5616caad"
    sha256 "01e0a1f00a4479c09c3d9631a65e7c84c545aa244756ba00a6989ef264bee827"
  end

  def install
    ENV.runtime_cpu_detection
    ENV["JAVA_HOME"] = Language::Java.java_home("25")

    platform = OS.kernel_name.downcase
    platform += "-arm64" if Hardware::CPU.arm?
    system "./gradlew", "--no-daemon", "-Dbuild.snapshot=false",
           ":distribution:archives:no-jdk-#{platform}-tar:assemble",
           ":plugins:mapper-murmur3:assemble"

    knn_lib = opt_libexec/"plugins/opensearch-knn/lib"
    knn_version = resource("knn-plugin").version

    mkdir "tar" do
      system "tar", "--strip-components=1", "-xf",
        Dir["../distribution/archives/no-jdk-#{platform}-tar/build/distributions/opensearch-*.tar.gz"].first

      libexec.install "bin", "lib", "modules", "agent"

      inreplace "config/opensearch.yml" do |s|
        s.gsub!(/#\s*cluster\.name: .*/, "cluster.name: opensearch_homebrew")
        s.sub!(%r{#\s*path\.data: /path/to.+$}, "path.data: #{var}/lib/opensearch/")
        s.sub!(%r{#\s*path\.logs: /path/to.+$}, "path.logs: #{var}/log/opensearch/")
      end

      inreplace "config/jvm.options", %r{logs/gc.log}, "#{var}/log/opensearch/gc.log"

      (Pathname.pwd/"config/jvm.options.d/knn.options").write "-Djava.library.path=#{knn_lib}\n"

      (etc/"opensearch").install Dir["config/*"]
    end

    inreplace libexec/"bin/opensearch-env",
              "if [ -z \"$OPENSEARCH_PATH_CONF\" ]; then OPENSEARCH_PATH_CONF=\"$OPENSEARCH_HOME\"/config; fi",
              "if [ -z \"$OPENSEARCH_PATH_CONF\" ]; then OPENSEARCH_PATH_CONF=\"#{etc}/opensearch\"; fi"

    bin.install libexec/"bin/opensearch",
                libexec/"bin/opensearch-keystore",
                libexec/"bin/opensearch-plugin",
                libexec/"bin/opensearch-shard"
    bin.env_script_all_files(libexec/"bin", JAVA_HOME: dep("openjdk").opt_prefix)

    murmur3 = Dir["plugins/mapper-murmur3/build/distributions/mapper-murmur3-*.zip"].first
    (libexec/"plugins/mapper-murmur3").mkpath
    system "unzip", "-q", murmur3, "-d", libexec/"plugins/mapper-murmur3"

    resource("knn-plugin").stage do
      (libexec/"plugins/opensearch-knn").install Dir["*"]
    end

    resource("knn-source").stage do
      resource("faiss").stage Pathname.pwd/"jni/external/faiss"

      cd "jni" do
        Dir["patches/faiss/*.patch"].each do |patch|
          system "patch", "-p1", "-s", "-d", "external/faiss", "-i", File.expand_path(patch)
        end

        system "cmake", "-S", ".", "-B", "build",
               "-DCONFIG_FAISS=ON",
               "-DKNN_PLUGIN_VERSION=#{knn_version}",
               "-DAPPLY_LIB_PATCHES=false",
               "-DCOMMIT_LIB_PATCHES=false",
               "-DBLA_VENDOR=Apple",
               "-DCMAKE_POLICY_VERSION_MINIMUM=3.5",
               "-DCMAKE_INSTALL_RPATH=@loader_path",
               "-DCMAKE_BUILD_WITH_INSTALL_RPATH=ON",
               *std_cmake_args
        system "cmake", "--build", "build",
               "--target", "opensearchknn_faiss", "opensearchknn_common", "opensearchknn_simd"

        (libexec/"plugins/opensearch-knn/lib").install Dir["build/release/*.jnilib"]
      end
    end

    (var/"lib/opensearch").mkpath
    (var/"log/opensearch").mkpath
    libexec.install_symlink etc/"opensearch" => "config"
  end

  post_install_steps do
    unless_path_exists "{{etc}}/opensearch/opensearch.keystore" do
      run "opensearch-keystore", args: ["create"], base: :bin
    end
  end

  def caveats
    <<~EOS
      Data:    #{var}/lib/opensearch/
      Logs:    #{var}/log/opensearch/opensearch_homebrew.log
      Plugins: #{opt_libexec}/plugins/
      Config:  #{etc}/opensearch/
    EOS
  end

  service do
    run opt_bin/"opensearch"
    working_dir var
    log_path var/"log/opensearch.log"
    error_log_path var/"log/opensearch.log"
  end

  test do
    plugins = shell_output("#{bin}/opensearch-plugin list")
    assert_match "mapper-murmur3", plugins
    assert_match "opensearch-knn", plugins
  end
end

# テスト用イメージ。gem まで入れておき、ジョブの実行中は何も取得しない。ソースは入れない（実行のたびに渡す）。
# 作り方: docker build -t rails-sample-test:local -f Dockerfile app
FROM ruby:3.3-slim AS build
RUN apt-get update -qq && apt-get install -y -qq --no-install-recommends build-essential libyaml-dev
WORKDIR /build
COPY Gemfile Gemfile.lock ./
RUN BUNDLE_FROZEN=1 bundle install --jobs 4 && rm -rf /usr/local/bundle/cache

FROM ruby:3.3-slim
ENV BUNDLE_FROZEN=1 RAILS_ENV=test
COPY --from=build /usr/local/bundle /usr/local/bundle

FROM gradle:8.12-jdk21 AS build
WORKDIR /app

RUN apt-get update && apt-get install -y git
RUN git clone https://github.com/peterarsentev/job4j_devops.git .

RUN gradle --no-daemon clean build -x test

FROM eclipse-temurin:21-jre
WORKDIR /app
COPY --from=build /app/build/libs/*.jar app.jar
EXPOSE 8080
ENTRYPOINT ["java", "-jar", "app.jar"]

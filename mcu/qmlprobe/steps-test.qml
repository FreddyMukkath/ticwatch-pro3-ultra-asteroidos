import QtQml
import QtSensors
QtObject {
    id: root
    property StepCounterSensor sensor: StepCounterSensor {
        active: true
        onReadingChanged: console.log("readingChanged:", reading, reading ? reading.steps : -1)
    }
    property Connections conn: Connections {
        target: root.sensor.reading
        function onTimestampChanged() { console.log("timestampChanged:", root.sensor.reading.timestamp, root.sensor.reading.steps) }
        function onStepsChanged() { console.log("stepsChanged:", root.sensor.reading.steps) }
    }
    property Timer poll: Timer {
        interval: 1500; repeat: true; running: true
        onTriggered: console.log("poll:", root.sensor.reading ? root.sensor.reading.steps : "no reading",
                                 root.sensor.reading ? root.sensor.reading.timestamp : "")
    }
}

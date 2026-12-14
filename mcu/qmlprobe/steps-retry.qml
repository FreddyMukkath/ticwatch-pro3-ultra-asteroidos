import QtQml
import QtSensors
QtObject {
    id: root
    property int tries: 0
    property bool got: false
    property StepCounterSensor sensor: StepCounterSensor { active: true; alwaysOn: true }
    property Connections conn: Connections {
        target: root.sensor.reading
        function onTimestampChanged() { root.got = true; console.log("value:", root.sensor.reading.steps, "after", root.tries, "restarts") }
    }
    property Timer retry: Timer {
        interval: 1500; repeat: true; running: !root.got && root.tries < 8
        onTriggered: { root.tries++; root.sensor.active = false; root.sensor.active = true; console.log("restart", root.tries) }
    }
}
